package casttest

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"sync"
	"time"

	"github.com/shelfd/shelfd/internal/cast"
)

// Receiver is an in-process TLS + Protobuf CastV2 loopback receiver for automated verification.
type Receiver struct {
	listener net.Listener
	Host     string
	Port     int

	mu                sync.Mutex
	appID             string
	rejectAppID       string
	transportID       string
	sessionID         string
	mediaSessionID    int
	playerState       string
	currentTime       float64
	duration          float64
	playbackRate      float64
	volume            float64
	muted             bool
	activeTrackIDs             []int
	currentItemID              int
	loadingItemID              int
	nextItemID                 int
	queueItemIDs               []int
	queueItemContentIDs        map[int]string
	coldLaunchMediaDrops       int
	delayedMediaNamespacePolls int
	simulateCafLoadingStatus   bool
	simulateLaunchStatus       bool
	broadcastReceiverStatus    bool
	simulateWarmLoad           bool
	sawQueueItemID             bool
	connectCountByDest         map[string]int
	lastConnectPayload         map[string]map[string]any
	maxPayloadBytes            int
	loadedContentIDs           []string
	loadedCustomData           []map[string]any
	fetchedURLs                map[string]int
	receivedCommands           []string
	lastUpdate                 time.Time
	verifyHTTPFetches          bool
}

func StartReceiver(verifyHTTPFetches bool) (*Receiver, error) {
	cert, err := generateSelfSignedCert()
	if err != nil {
		return nil, err
	}
	ln, err := tls.Listen("tcp", "127.0.0.1:0", &tls.Config{
		Certificates: []tls.Certificate{cert},
		MinVersion:   tls.VersionTLS12,
	})
	if err != nil {
		return nil, err
	}

	addr := ln.Addr().(*net.TCPAddr)
	r := &Receiver{
		listener:            ln,
		Host:                "127.0.0.1",
		Port:                addr.Port,
		transportID:         "web-casttest-1",
		sessionID:           "sess-casttest-1",
		mediaSessionID:      1,
		nextItemID:          1,
		queueItemContentIDs: make(map[int]string),
		connectCountByDest:  make(map[string]int),
		lastConnectPayload:  make(map[string]map[string]any),
		playerState:         "IDLE",
		playbackRate:        1.0,
		volume:              1.0,
		fetchedURLs:         make(map[string]int),
		lastUpdate:          time.Now(),
		verifyHTTPFetches:   verifyHTTPFetches,
	}

	go r.acceptLoop()
	return r, nil
}

func (r *Receiver) Close() error {
	return r.listener.Close()
}

func (r *Receiver) SetRejectAppID(badAppID string) {
	r.mu.Lock()
	r.rejectAppID = badAppID
	r.mu.Unlock()
}

func (r *Receiver) SetColdLaunchDrops(n int) {
	r.mu.Lock()
	r.coldLaunchMediaDrops = n
	r.mu.Unlock()
}

func (r *Receiver) SetDelayedMediaNamespacePolls(n int) {
	r.mu.Lock()
	r.delayedMediaNamespacePolls = n
	r.mu.Unlock()
}

func (r *Receiver) SetSimulateCafLoadingStatus(enabled bool) {
	r.mu.Lock()
	r.simulateCafLoadingStatus = enabled
	r.mu.Unlock()
}

func (r *Receiver) SetSimulateLaunchStatus(enabled, broadcastReceiverStatus bool) {
	r.mu.Lock()
	r.simulateLaunchStatus = enabled
	r.broadcastReceiverStatus = broadcastReceiverStatus
	r.mu.Unlock()
}

func (r *Receiver) SetSimulateWarmLoadBroadcast(enabled bool) {
	r.mu.Lock()
	r.simulateWarmLoad = enabled
	r.mu.Unlock()
}

func (r *Receiver) SawQueueItemID() bool {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.sawQueueItemID
}

func (r *Receiver) ConnectInfo() (map[string]int, map[string]map[string]any) {
	r.mu.Lock()
	defer r.mu.Unlock()
	counts := make(map[string]int, len(r.connectCountByDest))
	for k, v := range r.connectCountByDest {
		counts[k] = v
	}
	payloads := make(map[string]map[string]any, len(r.lastConnectPayload))
	for dest, p := range r.lastConnectPayload {
		cp := make(map[string]any, len(p))
		for k, v := range p {
			cp[k] = v
		}
		payloads[dest] = cp
	}
	return counts, payloads
}

func (r *Receiver) QueueState() (itemIDs []int, contentByID map[int]string, currentItemID int, maxPayloadBytes int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	itemIDs = append([]int(nil), r.queueItemIDs...)
	contentByID = make(map[int]string, len(r.queueItemContentIDs))
	for k, v := range r.queueItemContentIDs {
		contentByID[k] = v
	}
	return itemIDs, contentByID, r.currentItemID, r.maxPayloadBytes
}

func (r *Receiver) namespacesForAppLocked() []map[string]any {
	if r.delayedMediaNamespacePolls > 0 {
		r.delayedMediaNamespacePolls--
		return []map[string]any{}
	}
	return []map[string]any{{"name": cast.NamespaceMedia}}
}

func (r *Receiver) LaunchedAppAndCustomData() (string, []map[string]any) {
	r.mu.Lock()
	defer r.mu.Unlock()
	copied := make([]map[string]any, 0, len(r.loadedCustomData))
	for _, entry := range r.loadedCustomData {
		cp := make(map[string]any, len(entry))
		for k, v := range entry {
			cp[k] = v
		}
		copied = append(copied, cp)
	}
	return r.appID, copied
}

func (r *Receiver) Snapshot() (commands []string, contentIDs []string, fetched map[string]int, activeTracks []int) {
	r.mu.Lock()
	defer r.mu.Unlock()
	commands = append([]string(nil), r.receivedCommands...)
	contentIDs = append([]string(nil), r.loadedContentIDs...)
	fetched = make(map[string]int, len(r.fetchedURLs))
	for k, v := range r.fetchedURLs {
		fetched[k] = v
	}
	activeTracks = append([]int(nil), r.activeTrackIDs...)
	return
}

func (r *Receiver) acceptLoop() {
	for {
		conn, err := r.listener.Accept()
		if err != nil {
			return
		}
		go r.handleConn(conn)
	}
}

func (r *Receiver) handleConn(conn net.Conn) {
	defer conn.Close()
	for {
		msg, err := cast.ReadFrame(conn)
		if err != nil {
			return
		}
		if msg.PayloadType != cast.PayloadTypeString {
			continue
		}
		var req map[string]any
		if err := json.Unmarshal([]byte(msg.PayloadUTF8), &req); err != nil {
			continue
		}
		reqType, _ := req["type"].(string)
		reqID, _ := req["requestId"].(float64)

		r.mu.Lock()
		r.receivedCommands = append(r.receivedCommands, reqType)
		if n := len(msg.PayloadUTF8); n > r.maxPayloadBytes {
			r.maxPayloadBytes = n
		}
		r.mu.Unlock()

		switch msg.Namespace {
		case cast.NamespaceHeartbeat:
			if reqType == "PING" {
				r.send(conn, msg.DestinationID, msg.SourceID, cast.NamespaceHeartbeat, map[string]any{"type": "PONG"})
			}
		case cast.NamespaceConnection:
			if reqType == "CONNECT" {
				r.mu.Lock()
				r.connectCountByDest[msg.DestinationID]++
				cp := make(map[string]any, len(req))
				for k, v := range req {
					cp[k] = v
				}
				r.lastConnectPayload[msg.DestinationID] = cp
				r.mu.Unlock()
				continue
			}
			if reqType == "CLOSE" {
				return
			}
		case cast.NamespaceReceiver:
			r.handleReceiverCmd(conn, msg, req, reqType, int64(reqID))
		case cast.NamespaceMedia:
			r.handleMediaCmd(conn, msg, req, reqType, int64(reqID))
		}
	}
}

func (r *Receiver) handleReceiverCmd(conn net.Conn, msg *cast.CastMessage, req map[string]any, reqType string, reqID int64) {
	r.mu.Lock()
	switch reqType {
	case "LAUNCH":
		requestedApp, _ := req["appId"].(string)
		if r.rejectAppID != "" && requestedApp == r.rejectAppID {
			r.mu.Unlock()
			r.send(conn, cast.PlatformReceiverID, msg.SourceID, cast.NamespaceReceiver, map[string]any{
				"type":      "LAUNCH_ERROR",
				"reason":    "NOT_FOUND",
				"requestId": reqID,
			})
			return
		}
		r.appID = requestedApp
		if r.simulateLaunchStatus {
			broadcast := r.broadcastReceiverStatus
			namespaces := r.namespacesForAppLocked()
			statusCopy := map[string]any{
				"type":      "RECEIVER_STATUS",
				"requestId": 0,
				"status": map[string]any{
					"volume": map[string]any{"level": r.volume, "muted": r.muted},
					"applications": []map[string]any{{
						"appId":       r.appID,
						"sessionId":   r.sessionID,
						"transportId": r.transportID,
						"namespaces":  namespaces,
					}},
				},
			}
			r.mu.Unlock()
			r.send(conn, cast.PlatformReceiverID, msg.SourceID, cast.NamespaceReceiver, map[string]any{
				"type":            "LAUNCH_STATUS",
				"launchRequestId": reqID,
				"status":          "USER_ALLOWED",
			})
			if broadcast {
				go func() {
					time.Sleep(40 * time.Millisecond)
					r.send(conn, cast.PlatformReceiverID, "*", cast.NamespaceReceiver, statusCopy)
				}()
			}
			return
		}
	case "SET_VOLUME":
		if vol, _ := req["volume"].(map[string]any); vol != nil {
			if lvl, ok := vol["level"].(float64); ok {
				r.volume = lvl
			}
			if m, ok := vol["muted"].(bool); ok {
				r.muted = m
			}
		}
	case "STOP":
		r.playerState = "IDLE"
	}
	apps := []map[string]any{}
	if r.appID != "" {
		apps = append(apps, map[string]any{
			"appId":       r.appID,
			"sessionId":   r.sessionID,
			"transportId": r.transportID,
			"namespaces":  r.namespacesForAppLocked(),
		})
	}
	status := map[string]any{
		"type":      "RECEIVER_STATUS",
		"requestId": reqID,
		"status": map[string]any{
			"volume":       map[string]any{"level": r.volume, "muted": r.muted},
			"applications": apps,
		},
	}
	r.mu.Unlock()
	r.send(conn, cast.PlatformReceiverID, msg.SourceID, cast.NamespaceReceiver, status)
}

func (r *Receiver) handleMediaCmd(conn net.Conn, msg *cast.CastMessage, req map[string]any, reqType string, reqID int64) {
	var urlsToProbe []string
	respReqID := reqID

	r.mu.Lock()
	if r.coldLaunchMediaDrops > 0 {
		r.coldLaunchMediaDrops--
		r.mu.Unlock()
		return
	}
	r.advanceClockLocked()

	switch reqType {
	case "LOAD":
		if r.simulateWarmLoad {
			r.mediaSessionID++
			respReqID = 0
		}
		if r.simulateCafLoadingStatus {
			r.playerState = "IDLE"
			r.loadingItemID = 1
		} else {
			r.playerState = "PLAYING"
			r.loadingItemID = 0
		}
		r.currentTime, _ = req["currentTime"].(float64)
		r.currentItemID = 1
		r.activeTrackIDs = parseIntSlice(req["activeTrackIds"])
		if media, _ := req["media"].(map[string]any); media != nil {
			if cd, _ := media["customData"].(map[string]any); cd != nil {
				r.loadedCustomData = append(r.loadedCustomData, cd)
			} else if cd, _ := req["customData"].(map[string]any); cd != nil {
				r.loadedCustomData = append(r.loadedCustomData, cd)
			}
			if cid, _ := media["contentId"].(string); cid != "" {
				r.loadedContentIDs = append(r.loadedContentIDs, cid)
				urlsToProbe = append(urlsToProbe, cid)
			}
			if d, ok := media["duration"].(float64); ok && d > 0 {
				r.duration = d
			}
			if meta, _ := media["metadata"].(map[string]any); meta != nil {
				if imgs, _ := meta["images"].([]any); len(imgs) > 0 {
					if img, _ := imgs[0].(map[string]any); img != nil {
						if u, _ := img["url"].(string); u != "" {
							urlsToProbe = append(urlsToProbe, u)
						}
					}
				}
			}
			if trks, _ := media["tracks"].([]any); len(trks) > 0 && len(r.activeTrackIDs) > 0 {
				if trk, _ := trks[0].(map[string]any); trk != nil {
					if u, _ := trk["trackContentId"].(string); u != "" {
						urlsToProbe = append(urlsToProbe, u)
					}
				}
			}
		}
	case "QUEUE_LOAD":
		if r.simulateWarmLoad {
			r.mediaSessionID++
			respReqID = 0
		}
		startIdx := 0
		if si, ok := req["startIndex"].(float64); ok {
			startIdx = int(si)
		}
		if items, _ := req["items"].([]any); len(items) > 0 {
			for _, raw := range items {
				if item, _ := raw.(map[string]any); item != nil {
					if _, hasID := item["itemId"]; hasID {
						r.sawQueueItemID = true
						r.mu.Unlock()
						r.send(conn, r.transportID, msg.SourceID, cast.NamespaceMedia, map[string]any{
							"type":      "INVALID_REQUEST",
							"reason":    "INVALID_PARAMS",
							"requestId": reqID,
						})
						return
					}
				}
			}
			if startIdx >= len(items) {
				startIdx = 0
			}
			r.queueItemIDs = r.queueItemIDs[:0]
			r.queueItemContentIDs = make(map[int]string, len(items))
			for _, raw := range items {
				assigned := r.nextItemID
				r.nextItemID++
				r.queueItemIDs = append(r.queueItemIDs, assigned)
				if item, _ := raw.(map[string]any); item != nil {
					if media, _ := item["media"].(map[string]any); media != nil {
						if cd, _ := media["customData"].(map[string]any); cd != nil {
							r.loadedCustomData = append(r.loadedCustomData, cd)
						}
						if cid, _ := media["contentId"].(string); cid != "" {
							r.loadedContentIDs = append(r.loadedContentIDs, cid)
							r.queueItemContentIDs[assigned] = cid
						}
					}
				}
			}
			if activeItem, _ := items[startIdx].(map[string]any); activeItem != nil {
				r.currentItemID = r.queueItemIDs[startIdx]
				r.currentTime, _ = activeItem["startTime"].(float64)
				r.activeTrackIDs = parseIntSlice(activeItem["activeTrackIds"])
				if media, _ := activeItem["media"].(map[string]any); media != nil {
					if cid, _ := media["contentId"].(string); cid != "" {
						urlsToProbe = append(urlsToProbe, cid)
					}
				}
			}
		}
		if r.simulateCafLoadingStatus {
			r.playerState = "IDLE"
			r.loadingItemID = r.currentItemID
		} else {
			r.playerState = "PLAYING"
			r.loadingItemID = 0
		}
	case "QUEUE_INSERT":
		if items, _ := req["items"].([]any); len(items) > 0 {
			for _, raw := range items {
				if item, _ := raw.(map[string]any); item != nil {
					if _, hasID := item["itemId"]; hasID {
						r.sawQueueItemID = true
						r.mu.Unlock()
						r.send(conn, r.transportID, msg.SourceID, cast.NamespaceMedia, map[string]any{
							"type":      "INVALID_REQUEST",
							"reason":    "INVALID_PARAMS",
							"requestId": reqID,
						})
						return
					}
				}
			}
			insertedIDs := make([]int, 0, len(items))
			for _, raw := range items {
				assigned := r.nextItemID
				r.nextItemID++
				insertedIDs = append(insertedIDs, assigned)
				if item, _ := raw.(map[string]any); item != nil {
					if media, _ := item["media"].(map[string]any); media != nil {
						if cd, _ := media["customData"].(map[string]any); cd != nil {
							r.loadedCustomData = append(r.loadedCustomData, cd)
						}
						if cid, _ := media["contentId"].(string); cid != "" {
							r.loadedContentIDs = append(r.loadedContentIDs, cid)
							r.queueItemContentIDs[assigned] = cid
						}
					}
				}
			}
			insertIdx := -1
			if ib, ok := req["insertBefore"].(float64); ok {
				target := int(ib)
				for idx, id := range r.queueItemIDs {
					if id == target {
						insertIdx = idx
						break
					}
				}
			}
			if insertIdx >= 0 {
				next := make([]int, 0, len(r.queueItemIDs)+len(insertedIDs))
				next = append(next, r.queueItemIDs[:insertIdx]...)
				next = append(next, insertedIDs...)
				next = append(next, r.queueItemIDs[insertIdx:]...)
				r.queueItemIDs = next
			} else {
				r.queueItemIDs = append(r.queueItemIDs, insertedIDs...)
			}
		}
	case "QUEUE_UPDATE":
		if iid, ok := req["currentItemId"].(float64); ok {
			r.currentItemID = int(iid)
			r.currentTime = 0
		}
		if ct, ok := req["currentTime"].(float64); ok {
			r.currentTime = ct
		}
	case "PLAY":
		r.playerState = "PLAYING"
		r.loadingItemID = 0
	case "PAUSE":
		r.playerState = "PAUSED"
	case "STOP":
		r.playerState = "IDLE"
		r.loadingItemID = 0
	case "SEEK":
		if ct, ok := req["currentTime"].(float64); ok {
			r.currentTime = ct
		}
	case "SET_PLAYBACK_RATE":
		if pr, ok := req["playbackRate"].(float64); ok && pr > 0 {
			r.playbackRate = pr
		}
	case "EDIT_TRACKS_INFO":
		r.activeTrackIDs = parseIntSlice(req["activeTrackIds"])
	}
	r.lastUpdate = time.Now()

	entry := map[string]any{
		"mediaSessionId": r.mediaSessionID,
		"playerState":    r.playerState,
		"currentTime":    r.currentTime,
		"playbackRate":   r.playbackRate,
		"activeTrackIds": r.activeTrackIDs,
		"media":          map[string]any{"duration": r.duration},
	}
	if r.playerState == "IDLE" && r.loadingItemID > 0 {
		entry["loadingItemId"] = r.loadingItemID
		entry["extendedStatus"] = map[string]any{"playerState": "LOADING"}
	} else {
		entry["currentItemId"] = r.currentItemID
	}

	status := map[string]any{
		"type":      "MEDIA_STATUS",
		"requestId": respReqID,
		"status":    []map[string]any{entry},
	}
	verify := r.verifyHTTPFetches
	r.mu.Unlock()

	if verify {
		for _, u := range urlsToProbe {
			r.probeURL(u)
		}
	}
	r.send(conn, r.transportID, msg.SourceID, cast.NamespaceMedia, status)
}

func (r *Receiver) probeURL(rawURL string) {
	httpReq, err := http.NewRequest(http.MethodGet, rawURL, nil)
	if err != nil {
		return
	}
	httpReq.Header.Set("Range", "bytes=0-63")
	resp, err := (&http.Client{Timeout: 3 * time.Second}).Do(httpReq)
	if err != nil {
		return
	}
	_, _ = io.Copy(io.Discard, resp.Body)
	resp.Body.Close()

	r.mu.Lock()
	r.fetchedURLs[rawURL] = resp.StatusCode
	r.mu.Unlock()
}

func (r *Receiver) advanceClockLocked() {
	if r.playerState == "PLAYING" {
		elapsed := time.Since(r.lastUpdate).Seconds()
		r.currentTime += elapsed * r.playbackRate
	}
}

func (r *Receiver) send(conn net.Conn, src, dst, ns string, payload map[string]any) {
	raw, err := json.Marshal(payload)
	if err != nil {
		return
	}
	_ = cast.WriteFrame(conn, &cast.CastMessage{
		ProtocolVersion: cast.ProtocolVersionCastV2,
		SourceID:        src,
		DestinationID:   dst,
		Namespace:       ns,
		PayloadType:     cast.PayloadTypeString,
		PayloadUTF8:     string(raw),
	})
}

func parseIntSlice(v any) []int {
	raw, _ := v.([]any)
	out := make([]int, 0, len(raw))
	for _, item := range raw {
		if n, ok := item.(float64); ok {
			out = append(out, int(n))
		}
	}
	return out
}

func generateSelfSignedCert() (tls.Certificate, error) {
	priv, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("generate ecdsa key: %w", err)
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(1),
		Subject:      pkix.Name{CommonName: "shelfd-casttest"},
		NotBefore:    time.Now().Add(-time.Hour),
		NotAfter:     time.Now().Add(24 * time.Hour),
		KeyUsage:     x509.KeyUsageKeyEncipherment | x509.KeyUsageDigitalSignature,
		ExtKeyUsage:  []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
		IPAddresses:  []net.IP{net.ParseIP("127.0.0.1")},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &priv.PublicKey, priv)
	if err != nil {
		return tls.Certificate{}, fmt.Errorf("create cert: %w", err)
	}
	return tls.Certificate{
		Certificate: [][]byte{der},
		PrivateKey:  priv,
	}, nil
}
