package api_test

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/shelfd/shelfd/internal/api"
	"github.com/shelfd/shelfd/internal/cast"
	"github.com/shelfd/shelfd/internal/cast/casttest"
	"github.com/shelfd/shelfd/internal/events"
	"github.com/shelfd/shelfd/internal/repository"
)

func setupCastAPITest(t *testing.T, verifyHTTP bool) (*testFixture, *httptest.Server, *casttest.Receiver, *casttest.Receiver, cast.Manager, *events.Hub) {
	t.Helper()
	f := setupAPITest(t)

	tvRec, err := casttest.StartReceiver(verifyHTTP)
	if err != nil {
		t.Fatalf("start tv receiver: %v", err)
	}
	spkRec, err := casttest.StartReceiver(verifyHTTP)
	if err != nil {
		tvRec.Close()
		t.Fatalf("start speaker receiver: %v", err)
	}

	hub := events.NewHub()
	var srv *httptest.Server
	var mgr cast.Manager

	// Create HTTP test server first so LANBaseURL points directly to it.
	muxHandler := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		f.handler.ServeHTTP(w, r)
	})
	srv = httptest.NewServer(muxHandler)

	configStore := cast.NewConfigStore(f.dataDir, "")
	mgr = cast.NewManager(cast.ManagerConfig{
		Repo:        f.repo,
		Hub:         hub,
		LibraryDir:  f.libDir,
		DataDir:     f.dataDir,
		LANBaseURL:  srv.URL,
		ConfigStore: configStore,
		StaticDevices: []cast.Device{
			{ID: "tv-1", Name: "Living Room TV", Model: "Chromecast", Host: tvRec.Host, Port: tvRec.Port, HasVideo: true, HasAudio: true, IsStatic: true},
			{ID: "spk-1", Name: "Bedroom Speaker", Model: "Nest Audio", Host: spkRec.Host, Port: spkRec.Port, HasVideo: false, HasAudio: true, IsStatic: true},
		},
		PollInterval:  150 * time.Millisecond,
		ProgressEvery: 200 * time.Millisecond,
		TokenMinter: func(userID, username, bookID string, ttl time.Duration) (string, error) {
			tok, _, err := api.GenerateCastMediaJWT(userID, username, bookID, f.jwtSecret, ttl)
			return tok, err
		},
	})

	f.handler = api.NewRouter(api.RouterConfig{
		Repo:            f.repo,
		CastManager:     mgr,
		CastConfigStore: configStore,
		Hub:             hub,
		DataDir:         f.dataDir,
		LibraryDir:      f.libDir,
		JWTSecret:       f.jwtSecret,
	})

	return f, srv, tvRec, spkRec, mgr, hub
}

func TestCastAPI_EndToEndAudioReadalongMultiTrackAndProgress(t *testing.T) {
	f, srv, tvRec, spkRec, mgr, hub := setupCastAPITest(t, true)
	defer mgr.Close()
	defer spkRec.Close()
	defer tvRec.Close()
	defer srv.Close()
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)
	user, _ := f.repo.GetUserByUsername(context.Background(), "admin")

	// Seed a multi-track SMIL EPUB with cover art.
	epubBytes := buildLargeAudioEPUB(t, bytes.Repeat([]byte{0x49, 0x44, 0x33}, 512))
	bookRel := filepath.Join("Test Author", "Cast Readalong", "Cast Readalong.epub")
	bookFull := filepath.Join(f.libDir, bookRel)
	if err := os.MkdirAll(filepath.Dir(bookFull), 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(bookFull, epubBytes, 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	coverRel := filepath.Join("Test Author", "Cast Readalong", "cover.jpg")
	if err := os.WriteFile(filepath.Join(f.libDir, coverRel), bytes.Repeat([]byte{0xFF, 0xD8}, 64), 0644); err != nil {
		t.Fatalf("write cover: %v", err)
	}

	dur := 9.0
	book := &repository.Book{
		Title:           "Cast Readalong",
		FilePath:        bookRel,
		CoverPath:       &coverRel,
		BookType:        "ebook",
		DurationSeconds: &dur,
	}
	if err := f.repo.CreateBook(context.Background(), book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	// Subscribe to SSE hub to verify cast_status broadcasts.
	evCh, unsub := hub.Subscribe()
	defer unsub()

	// 1. List devices.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/cast/devices?refresh=true", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/cast/devices expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var devResp struct {
		Devices []cast.Device `json:"devices"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &devResp); err != nil || len(devResp.Devices) < 2 {
		t.Fatalf("expected >= 2 static devices, got %+v (%v)", devResp, err)
	}

	// 2. Start multi-track SMIL Cast session on Living Room TV with captions enabled.
	startBody, _ := json.Marshal(map[string]any{
		"device_id":        "tv-1",
		"book_id":          book.ID,
		"position_seconds": 1.0,
		"speed":            1.25,
		"captions_enabled": true,
	})
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(startBody))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session expected 200, got %d: %s", rec.Code, rec.Body.String())
	}

	// Verify real CastV2 QUEUE_LOAD and HTTP 206 media pull on loopback server.
	cmds, contentIDs, fetched, activeTracks := tvRec.Snapshot()
	if len(contentIDs) != 2 {
		t.Fatalf("expected 2 multi-track SMIL items queued, got %d (%v)", len(contentIDs), contentIDs)
	}
	if len(activeTracks) != 1 || activeTracks[0] != 1 {
		t.Fatalf("expected captions activeTrackIds [1] on video TV, got %v", activeTracks)
	}
	if len(fetched) == 0 {
		t.Fatalf("expected loopback receiver to perform HTTP range fetch on loaded contentId")
	}
	for u, code := range fetched {
		if code != http.StatusOK && code != http.StatusPartialContent {
			t.Fatalf("receiver HTTP fetch %s returned unexpected status %d", u, code)
		}
	}
	_ = cmds

	// 3. Cross-track global seek to 6.0s (item 2 local 2.0s) and pause.
	seekBody, _ := json.Marshal(map[string]any{"action": "seek", "position_seconds": 6.0})
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session/control", bytes.NewReader(seekBody))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("seek control failed: %d %s", rec.Code, rec.Body.String())
	}
	var ctrlResp struct {
		Session cast.SessionSnapshot `json:"session"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &ctrlResp)
	if ctrlResp.Session.PositionSeconds < 5.9 {
		t.Fatalf("expected global position >= 5.9 after cross-track seek, got %f", ctrlResp.Session.PositionSeconds)
	}

	// 4. Verify SSE cast_status event was broadcast.
	sawCastStatus := false
	deadline := time.After(1 * time.Second)
	for !sawCastStatus {
		select {
		case evt := <-evCh:
			if evt.Type == events.EventCastStatus {
				sawCastStatus = true
			}
		case <-deadline:
			t.Fatalf("timed out waiting for SSE cast_status event")
		}
	}

	// 5. Stop session and verify server-side SQLite audiobook progress persisted.
	req = httptest.NewRequest(http.MethodDelete, "/api/v1/cast/session", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("DELETE /api/v1/cast/session expected 200, got %d", rec.Code)
	}

	prog, err := f.repo.GetAudiobookProgress(context.Background(), book.ID, user.ID)
	if err != nil || prog == nil || prog.PositionSeconds < 5.9 {
		t.Fatalf("expected persisted SQLite progress >= 5.9, got %+v (%v)", prog, err)
	}

	// 6. Verify scoped cast:media token cannot control /api/v1/cast/session (403 Forbidden).
	castTok, _, _ := api.GenerateCastMediaJWT(user.ID, user.Username, book.ID, f.jwtSecret, time.Hour)
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session?token="+castTok, bytes.NewReader(startBody))
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusForbidden {
		t.Fatalf("expected 403 when using cast:media token on /api/v1/cast/session, got %d", rec.Code)
	}
}

func BenchmarkCastControlRoundTrip(b *testing.B) {
	rec, err := casttest.StartReceiver(false)
	if err != nil {
		b.Fatalf("StartReceiver: %v", err)
	}
	defer rec.Close()

	ctx := context.Background()
	client, err := cast.DialClient(ctx, rec.Host, rec.Port, cast.ClientCallbacks{})
	if err != nil {
		b.Fatalf("DialClient: %v", err)
	}
	defer client.Close()

	if _, err := client.Launch(ctx, cast.DefaultMediaReceiverAppID); err != nil {
		b.Fatalf("Launch: %v", err)
	}
	if _, err := client.Load(ctx, cast.MediaInformation{
		ContentID:   "http://127.0.0.1:8080/stream",
		ContentType: "audio/mpeg",
		StreamType:  "BUFFERED",
	}, 0, nil); err != nil {
		b.Fatalf("Load: %v", err)
	}

	b.ResetTimer()
	b.ReportAllocs()
	for i := 0; i < b.N; i++ {
		if _, err := client.Seek(ctx, float64(i%60)); err != nil {
			b.Fatalf("Seek: %v", err)
		}
	}
}

func TestCastConfigAndCustomReceiverLaunch(t *testing.T) {
	f, srv, tvRec, spkRec, mgr, _ := setupCastAPITest(t, false)
	defer mgr.Close()
	defer spkRec.Close()
	defer tvRec.Close()
	defer srv.Close()
	defer f.db.Close()
	defer f.repo.Close()

	token := f.loginAndGetToken(t)

	epubBytes := buildLargeAudioEPUB(t, bytes.Repeat([]byte{0x49, 0x44, 0x33}, 128))
	bookRel := filepath.Join("Test Author", "TV Cast Book", "TV Cast Book.epub")
	bookFull := filepath.Join(f.libDir, bookRel)
	if err := os.MkdirAll(filepath.Dir(bookFull), 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(bookFull, epubBytes, 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	dur := 9.0
	book := &repository.Book{
		Title:           "TV Cast Book",
		FilePath:        bookRel,
		BookType:        "ebook",
		DurationSeconds: &dur,
	}
	if err := f.repo.CreateBook(context.Background(), book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	// 1. Default GET /api/v1/cast/config.
	req := httptest.NewRequest(http.MethodGet, "/api/v1/cast/config", nil)
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("GET /api/v1/cast/config expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var cfgResp struct {
		EffectiveAppID           string `json:"effective_app_id"`
		CustomReceiverConfigured bool   `json:"custom_receiver_configured"`
		ReceiverURL              string `json:"receiver_url"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &cfgResp); err != nil {
		t.Fatalf("decode config: %v", err)
	}
	if cfgResp.EffectiveAppID != cast.DefaultMediaReceiverAppID || cfgResp.CustomReceiverConfigured {
		t.Fatalf("unexpected default cast config: %+v", cfgResp)
	}
	if !strings.HasSuffix(cfgResp.ReceiverURL, "/cast/receiver/") {
		t.Fatalf("expected receiver_url ending in /cast/receiver/, got %q", cfgResp.ReceiverURL)
	}

	// 2. Invalid PUT returns 400.
	badBody := `{"receiver_app_id":"bad id!"}`
	req = httptest.NewRequest(http.MethodPut, "/api/v1/cast/config", strings.NewReader(badBody))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadRequest {
		t.Fatalf("expected 400 for invalid app ID, got %d", rec.Code)
	}

	// 3. Valid PUT saves custom receiver App ID.
	req = httptest.NewRequest(http.MethodPut, "/api/v1/cast/config", strings.NewReader(`{"receiver_app_id":"A1B2C3D4"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("PUT /api/v1/cast/config expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &cfgResp)
	if cfgResp.EffectiveAppID != "A1B2C3D4" || !cfgResp.CustomReceiverConfigured {
		t.Fatalf("unexpected updated config: %+v", cfgResp)
	}

	// 4. Video TV launches custom app ID and attaches customData.shelfd.
	startTV, _ := json.Marshal(map[string]any{"device_id": "tv-1", "book_id": book.ID})
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(startTV))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session (tv) expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	var sessResp struct {
		Session cast.SessionSnapshot `json:"session"`
	}
	_ = json.Unmarshal(rec.Body.Bytes(), &sessResp)
	if sessResp.Session.AppID != "A1B2C3D4" {
		t.Fatalf("expected session.AppID A1B2C3D4, got %q", sessResp.Session.AppID)
	}
	tvApp, tvCustomData := tvRec.LaunchedAppAndCustomData()
	if tvApp != "A1B2C3D4" {
		t.Fatalf("expected TV launched app A1B2C3D4, got %q", tvApp)
	}
	if len(tvCustomData) == 0 {
		t.Fatalf("expected customData attached on TV load/queue_load")
	}
	shelfdData, ok := tvCustomData[0]["shelfd"].(map[string]any)
	if !ok {
		t.Fatalf("expected customData.shelfd map, got %+v", tvCustomData[0])
	}
	if shelfdData["bookId"] != book.ID || shelfdData["apiBase"] == "" || shelfdData["token"] == "" {
		t.Fatalf("incomplete customData.shelfd: %+v", shelfdData)
	}
	if _, hasBegin := shelfdData["trackGlobalBegin"]; !hasBegin {
		t.Fatalf("expected trackGlobalBegin in customData.shelfd: %+v", shelfdData)
	}
	if _, hasEnd := shelfdData["trackGlobalEnd"]; !hasEnd {
		t.Fatalf("expected trackGlobalEnd in customData.shelfd: %+v", shelfdData)
	}

	// 5. Audio-only speaker still launches CC1AD845.
	startSpk, _ := json.Marshal(map[string]any{"device_id": "spk-1", "book_id": book.ID})
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(startSpk))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session (speaker) expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	spkApp, _ := spkRec.LaunchedAppAndCustomData()
	if spkApp != cast.DefaultMediaReceiverAppID {
		t.Fatalf("expected speaker launched app %s, got %q", cast.DefaultMediaReceiverAppID, spkApp)
	}

	// 6. LAUNCH_ERROR fails cleanly with 502 and surfaces NOT_FOUND.
	tvRec.SetRejectAppID("BADAPP01")
	req = httptest.NewRequest(http.MethodPut, "/api/v1/cast/config", strings.NewReader(`{"receiver_app_id":"BADAPP01"}`))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("PUT BADAPP01 expected 200, got %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(startTV))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusBadGateway || !strings.Contains(rec.Body.String(), "NOT_FOUND") {
		t.Fatalf("expected 502 containing NOT_FOUND, got %d: %s", rec.Code, rec.Body.String())
	}

	// 7. Clearing override reverts TV launches back to CC1AD845.
	req = httptest.NewRequest(http.MethodPut, "/api/v1/cast/config", strings.NewReader(`{"receiver_app_id":""}`))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("PUT clear expected 200, got %d", rec.Code)
	}
	req = httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(startTV))
	req.Header.Set("Authorization", "Bearer "+token)
	rec = httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session after clear expected 200, got %d: %s", rec.Code, rec.Body.String())
	}
	tvAppAfterClear, _ := tvRec.LaunchedAppAndCustomData()
	if tvAppAfterClear != cast.DefaultMediaReceiverAppID {
		t.Fatalf("expected TV app reverted to %s after clear, got %q", cast.DefaultMediaReceiverAppID, tvAppAfterClear)
	}
}

func TestCastStartSession_ForwardsHTTPSOriginWhenLANBaseURLUnset(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	tvRec, err := casttest.StartReceiver(false)
	if err != nil {
		t.Fatalf("start tv receiver: %v", err)
	}
	defer tvRec.Close()

	hub := events.NewHub()
	configStore := cast.NewConfigStore(f.dataDir, "A1B2C3D4")
	mgr := cast.NewManager(cast.ManagerConfig{
		Repo:        f.repo,
		Hub:         hub,
		LibraryDir:  f.libDir,
		DataDir:     f.dataDir,
		LANBaseURL:  "",
		ConfigStore: configStore,
		StaticDevices: []cast.Device{
			{ID: "tv-1", Name: "Living Room TV", Model: "Chromecast", Host: tvRec.Host, Port: tvRec.Port, HasVideo: true, HasAudio: true, IsStatic: true},
		},
		PollInterval:  150 * time.Millisecond,
		ProgressEvery: 200 * time.Millisecond,
		TokenMinter: func(userID, username, bookID string, ttl time.Duration) (string, error) {
			tok, _, err := api.GenerateCastMediaJWT(userID, username, bookID, f.jwtSecret, ttl)
			return tok, err
		},
	})
	defer mgr.Close()

	f.handler = api.NewRouter(api.RouterConfig{
		Repo:            f.repo,
		CastManager:     mgr,
		CastConfigStore: configStore,
		Hub:             hub,
		DataDir:         f.dataDir,
		LibraryDir:      f.libDir,
		JWTSecret:       f.jwtSecret,
	})

	token := f.loginAndGetToken(t)
	epubBytes := buildLargeAudioEPUB(t, bytes.Repeat([]byte{0x49, 0x44, 0x33}, 64))
	bookRel := filepath.Join("Test Author", "HTTPS Cast Book", "HTTPS Cast Book.epub")
	bookFull := filepath.Join(f.libDir, bookRel)
	if err := os.MkdirAll(filepath.Dir(bookFull), 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(bookFull, epubBytes, 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	dur := 9.0
	book := &repository.Book{
		Title:           "HTTPS Cast Book",
		FilePath:        bookRel,
		BookType:        "ebook",
		DurationSeconds: &dur,
	}
	if err := f.repo.CreateBook(context.Background(), book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	body, _ := json.Marshal(map[string]any{"device_id": "tv-1", "book_id": book.ID})
	req := httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(body))
	req.Host = "shelfd.domain.tld"
	req.Header.Set("X-Forwarded-Proto", "https")
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session expected 200, got %d: %s", rec.Code, rec.Body.String())
	}

	_, customData := tvRec.LaunchedAppAndCustomData()
	if len(customData) == 0 {
		t.Fatalf("expected customData attached on TV load/queue_load")
	}
	shelfdData, ok := customData[0]["shelfd"].(map[string]any)
	if !ok {
		t.Fatalf("expected customData.shelfd map, got %+v", customData[0])
	}
	if got := shelfdData["apiBase"]; got != "https://shelfd.domain.tld" {
		t.Fatalf("expected customData.shelfd.apiBase = %q, got %q", "https://shelfd.domain.tld", got)
	}
}

func TestCastStartSession_ColdLaunchAndCafLoadingStatus(t *testing.T) {
	f := setupAPITest(t)
	defer f.db.Close()
	defer f.repo.Close()

	tvRec, err := casttest.StartReceiver(false)
	if err != nil {
		t.Fatalf("start tv receiver: %v", err)
	}
	defer tvRec.Close()
	tvRec.SetColdLaunchDrops(2)
	tvRec.SetSimulateCafLoadingStatus(true)

	hub := events.NewHub()
	configStore := cast.NewConfigStore(f.dataDir, "A1B2C3D4")
	mgr := cast.NewManager(cast.ManagerConfig{
		Repo:        f.repo,
		Hub:         hub,
		LibraryDir:  f.libDir,
		DataDir:     f.dataDir,
		LANBaseURL:  "https://shelfd.domain.tld",
		ConfigStore: configStore,
		StaticDevices: []cast.Device{
			{ID: "tv-1", Name: "Living Room TV", Model: "SmartTV 4K", Host: tvRec.Host, Port: tvRec.Port, HasVideo: true, HasAudio: true, IsStatic: true},
		},
		PollInterval:  150 * time.Millisecond,
		ProgressEvery: 200 * time.Millisecond,
		TokenMinter: func(userID, username, bookID string, ttl time.Duration) (string, error) {
			tok, _, err := api.GenerateCastMediaJWT(userID, username, bookID, f.jwtSecret, ttl)
			return tok, err
		},
	})
	defer mgr.Close()

	f.handler = api.NewRouter(api.RouterConfig{
		Repo:            f.repo,
		CastManager:     mgr,
		CastConfigStore: configStore,
		Hub:             hub,
		DataDir:         f.dataDir,
		LibraryDir:      f.libDir,
		JWTSecret:       f.jwtSecret,
	})

	token := f.loginAndGetToken(t)
	epubBytes := buildLargeAudioEPUB(t, bytes.Repeat([]byte{0x49, 0x44, 0x33}, 64))
	bookRel := filepath.Join("Test Author", "Cold Launch Book", "Cold Launch Book.epub")
	bookFull := filepath.Join(f.libDir, bookRel)
	if err := os.MkdirAll(filepath.Dir(bookFull), 0755); err != nil {
		t.Fatalf("mkdir: %v", err)
	}
	if err := os.WriteFile(bookFull, epubBytes, 0644); err != nil {
		t.Fatalf("write epub: %v", err)
	}
	dur := 9.0
	book := &repository.Book{
		Title:           "Cold Launch Book",
		FilePath:        bookRel,
		BookType:        "ebook",
		DurationSeconds: &dur,
	}
	if err := f.repo.CreateBook(context.Background(), book); err != nil {
		t.Fatalf("create book: %v", err)
	}

	body, _ := json.Marshal(map[string]any{
		"device_id":        "tv-1",
		"book_id":          book.ID,
		"position_seconds": 5.5,
		"speed":            1.25,
	})
	req := httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+token)
	rec := httptest.NewRecorder()
	f.handler.ServeHTTP(rec, req)
	if rec.Code != http.StatusOK {
		t.Fatalf("POST /api/v1/cast/session expected 200 after cold-launch drops, got %d: %s", rec.Code, rec.Body.String())
	}
	if tvRec.SawQueueItemID() {
		t.Fatalf("expected QUEUE_LOAD items to omit client-supplied itemId")
	}

	var sessResp struct {
		Session cast.SessionSnapshot `json:"session"`
	}
	if err := json.Unmarshal(rec.Body.Bytes(), &sessResp); err != nil {
		t.Fatalf("unmarshal session: %v", err)
	}
	if sessResp.Session.Phase != cast.PhaseLoading {
		t.Fatalf("expected phase %q during CAF IDLE+LOADING, got %q", cast.PhaseLoading, sessResp.Session.Phase)
	}
	if sessResp.Session.PositionSeconds < 5.4 || sessResp.Session.PositionSeconds > 5.6 {
		t.Fatalf("expected preserved global position ~5.5 during LOADING, got %f", sessResp.Session.PositionSeconds)
	}
	if sessResp.Session.Speed != 1.25 {
		t.Fatalf("expected speed 1.25 preserved during LOADING, got %f", sessResp.Session.Speed)
	}
}

func TestCastStartSession_Firmware374LaunchStatusAndWarmLoad(t *testing.T) {
	for _, tc := range []struct {
		name                    string
		broadcastReceiverStatus bool
	}{
		{name: "cold_broadcast_requestId_0", broadcastReceiverStatus: true},
		{name: "warm_get_status_only", broadcastReceiverStatus: false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			f := setupAPITest(t)
			defer f.db.Close()
			defer f.repo.Close()

			tvRec, err := casttest.StartReceiver(false)
			if err != nil {
				t.Fatalf("start tv receiver: %v", err)
			}
			defer tvRec.Close()
			tvRec.SetSimulateLaunchStatus(true, tc.broadcastReceiverStatus)
			tvRec.SetSimulateWarmLoadBroadcast(true)

			hub := events.NewHub()
			configStore := cast.NewConfigStore(f.dataDir, "3400ADE1")
			mgr := cast.NewManager(cast.ManagerConfig{
				Repo:        f.repo,
				Hub:         hub,
				LibraryDir:  f.libDir,
				DataDir:     f.dataDir,
				LANBaseURL:  "https://shelfd.domain.tld",
				ConfigStore: configStore,
				StaticDevices: []cast.Device{
					{ID: "tv-1", Name: "Living Room TV", Model: "SmartTV 4K", Host: tvRec.Host, Port: tvRec.Port, HasVideo: true, HasAudio: true, IsStatic: true},
				},
				PollInterval:  150 * time.Millisecond,
				ProgressEvery: 200 * time.Millisecond,
				TokenMinter: func(userID, username, bookID string, ttl time.Duration) (string, error) {
					tok, _, err := api.GenerateCastMediaJWT(userID, username, bookID, f.jwtSecret, ttl)
					return tok, err
				},
			})
			defer mgr.Close()

			f.handler = api.NewRouter(api.RouterConfig{
				Repo:            f.repo,
				CastManager:     mgr,
				CastConfigStore: configStore,
				Hub:             hub,
				DataDir:         f.dataDir,
				LibraryDir:      f.libDir,
				JWTSecret:       f.jwtSecret,
			})

			token := f.loginAndGetToken(t)
			epubBytes := buildLargeAudioEPUB(t, bytes.Repeat([]byte{0x49, 0x44, 0x33}, 64))
			bookRel := filepath.Join("Test Author", "Firmware 374 Book", "Firmware 374 Book.epub")
			bookFull := filepath.Join(f.libDir, bookRel)
			if err := os.MkdirAll(filepath.Dir(bookFull), 0755); err != nil {
				t.Fatalf("mkdir: %v", err)
			}
			if err := os.WriteFile(bookFull, epubBytes, 0644); err != nil {
				t.Fatalf("write epub: %v", err)
			}
			dur := 9.0
			book := &repository.Book{
				Title:           "Firmware 374 Book",
				FilePath:        bookRel,
				BookType:        "ebook",
				DurationSeconds: &dur,
			}
			if err := f.repo.CreateBook(context.Background(), book); err != nil {
				t.Fatalf("create book: %v", err)
			}

			body, _ := json.Marshal(map[string]any{
				"device_id":        "tv-1",
				"book_id":          book.ID,
				"position_seconds": 4.5,
				"speed":            1.0,
			})
			req := httptest.NewRequest(http.MethodPost, "/api/v1/cast/session", bytes.NewReader(body))
			req.Header.Set("Authorization", "Bearer "+token)
			rec := httptest.NewRecorder()
			f.handler.ServeHTTP(rec, req)
			if rec.Code != http.StatusOK {
				t.Fatalf("POST /api/v1/cast/session expected 200 for %s, got %d: %s", tc.name, rec.Code, rec.Body.String())
			}
			var sessResp struct {
				Session cast.SessionSnapshot `json:"session"`
			}
			if err := json.Unmarshal(rec.Body.Bytes(), &sessResp); err != nil {
				t.Fatalf("unmarshal session: %v", err)
			}
			if sessResp.Session.AppID != "3400ADE1" {
				t.Fatalf("expected appId 3400ADE1, got %q", sessResp.Session.AppID)
			}
			if sessResp.Session.Phase != cast.PhasePlaying && sessResp.Session.Phase != cast.PhaseLoading {
				t.Fatalf("expected active phase, got %q", sessResp.Session.Phase)
			}
		})
	}
}

