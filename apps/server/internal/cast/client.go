package cast

import (
	"context"
	"crypto/tls"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type ReceiverStatus struct {
	SessionID   string
	TransportID string
	AppID       string
	Volume      float64
	Muted       bool
	Namespaces  []string
}

func (r ReceiverStatus) SupportsNamespace(ns string) bool {
	for _, n := range r.Namespaces {
		if n == ns {
			return true
		}
	}
	return false
}

type MediaStatus struct {
	MediaSessionID      int
	PlayerState         string
	IdleReason          string
	CurrentTime         float64
	Duration            float64
	PlaybackRate        float64
	CurrentItemID       int
	LoadingItemID       int
	ExtendedPlayerState string
	ActiveTrackIDs      []int
}

func (m MediaStatus) IsLoading() bool {
	return strings.EqualFold(m.PlayerState, "LOADING") ||
		strings.EqualFold(m.ExtendedPlayerState, "LOADING") ||
		(strings.EqualFold(m.PlayerState, "IDLE") && m.LoadingItemID > 0)
}

type ClientCallbacks struct {
	OnReceiverStatus func(ReceiverStatus)
	OnMediaStatus    func(MediaStatus)
	OnDisconnect     func(error)
}

var errCastRequestTimeout = errors.New("cast request timed out")

type Client struct {
	host      string
	port      int
	senderID  string
	callbacks ClientCallbacks

	conn    net.Conn
	writeMu sync.Mutex

	stateMu         sync.RWMutex
	launchedAppID   string
	transportID     string
	sessionID       string
	launchErrReason string
	hasLaunchErr    bool
	openChannels    map[string]bool
	appNamespaces   []string
	sawMediaMsg     bool
	mediaSessID     int
	closed          bool

	reqSeq              atomic.Int64
	pendMu              sync.Mutex
	pending             map[int64]chan map[string]any
	pendingLoadCh       chan map[string]any
	pendingLoadPrevSess int

	statusCh chan struct{}
	stopCh   chan struct{}
	stopOnce sync.Once
	lastPong atomic.Int64
}

func connectPayload() map[string]any {
	return map[string]any{
		"type":      "CONNECT",
		"origin":    map[string]any{},
		"userAgent": "Shelfd/1.0",
		"senderInfo": map[string]any{
			"sdkType":        2,
			"version":        "15.605.1.3",
			"browserVersion": "44.0.2403.30",
			"platform":       4,
			"systemVersion":  "Linux",
			"connectionType": 1,
		},
	}
}

func closePayload() map[string]any {
	return map[string]any{
		"type":   "CLOSE",
		"origin": map[string]any{},
	}
}

func (c *Client) ensureChannelConnected(dest string) error {
	c.stateMu.Lock()
	if c.openChannels == nil {
		c.openChannels = make(map[string]bool)
	}
	if c.openChannels[dest] {
		c.stateMu.Unlock()
		return nil
	}
	c.openChannels[dest] = true
	c.stateMu.Unlock()

	if err := c.sendJSON(dest, NamespaceConnection, connectPayload()); err != nil {
		c.stateMu.Lock()
		delete(c.openChannels, dest)
		c.stateMu.Unlock()
		return err
	}
	return nil
}

func DialClient(ctx context.Context, host string, port int, cb ClientCallbacks) (*Client, error) {
	if port <= 0 {
		port = 8009
	}
	dialer := &net.Dialer{Timeout: 5 * time.Second}
	rawConn, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(host, fmt.Sprintf("%d", port)))
	if err != nil {
		return nil, fmt.Errorf("dial cast %s:%d: %w", host, port, err)
	}
	tlsConn := tls.Client(rawConn, &tls.Config{
		MinVersion:         tls.VersionTLS12,
		InsecureSkipVerify: true, // Cast devices present device-signed peer certificates on LAN port 8009.
	})
	if err := tlsConn.HandshakeContext(ctx); err != nil {
		rawConn.Close()
		return nil, fmt.Errorf("tls handshake %s:%d: %w", host, port, err)
	}

	c := &Client{
		host:         host,
		port:         port,
		senderID:     DefaultSenderID,
		callbacks:    cb,
		conn:         tlsConn,
		openChannels: make(map[string]bool),
		pending:      make(map[int64]chan map[string]any),
		statusCh:     make(chan struct{}, 1),
		stopCh:       make(chan struct{}),
	}
	c.lastPong.Store(time.Now().UnixNano())

	go c.readLoop()
	go c.heartbeatLoop()

	if err := c.ensureChannelConnected(PlatformReceiverID); err != nil {
		c.Close()
		return nil, fmt.Errorf("platform connect: %w", err)
	}
	return c, nil
}

func (c *Client) Close() error {
	var err error
	c.stopOnce.Do(func() {
		c.stateMu.Lock()
		c.closed = true
		tid := c.transportID
		closeTransport := tid != "" && c.openChannels[tid]
		closePlatform := c.openChannels[PlatformReceiverID]
		delete(c.openChannels, tid)
		delete(c.openChannels, PlatformReceiverID)
		c.stateMu.Unlock()

		close(c.stopCh)
		if closeTransport {
			_ = c.sendJSON(tid, NamespaceConnection, closePayload())
		}
		if closePlatform {
			_ = c.sendJSON(PlatformReceiverID, NamespaceConnection, closePayload())
		}
		err = c.conn.Close()

		c.pendMu.Lock()
		for id, ch := range c.pending {
			close(ch)
			delete(c.pending, id)
		}
		if c.pendingLoadCh != nil {
			close(c.pendingLoadCh)
			c.pendingLoadCh = nil
		}
		c.pendMu.Unlock()
	})
	return err
}

func (c *Client) getLaunchError() (string, bool) {
	c.stateMu.RLock()
	defer c.stateMu.RUnlock()
	return c.launchErrReason, c.hasLaunchErr
}

func (c *Client) Launch(ctx context.Context, appID string) (ReceiverStatus, error) {
	return c.LaunchWithTimeouts(ctx, appID, 35*time.Second, 1200*time.Millisecond, 250*time.Millisecond)
}

func (c *Client) LaunchWithTimeouts(ctx context.Context, appID string, readyTimeout, probeTimeout, retryDelay time.Duration) (ReceiverStatus, error) {
	if appID == "" {
		appID = DefaultMediaReceiverAppID
	}
	if readyTimeout <= 0 {
		readyTimeout = 35 * time.Second
	}
	if probeTimeout <= 0 {
		probeTimeout = 1200 * time.Millisecond
	}
	if retryDelay <= 0 {
		retryDelay = 250 * time.Millisecond
	}

	c.stateMu.Lock()
	c.launchedAppID = appID
	c.transportID = ""
	c.sessionID = ""
	c.launchErrReason = ""
	c.hasLaunchErr = false
	c.appNamespaces = nil
	c.sawMediaMsg = false
	c.stateMu.Unlock()

	deadline := time.Now().Add(readyTimeout)
	isMediaReady := func(s ReceiverStatus) bool {
		if s.TransportID == "" {
			return false
		}
		c.stateMu.RLock()
		appNS := c.appNamespaces
		c.stateMu.RUnlock()
		if s.SupportsNamespace(NamespaceMedia) || (ReceiverStatus{Namespaces: appNS}).SupportsNamespace(NamespaceMedia) {
			return true
		}
		// Fallback for non-standard receivers that omit namespaces in RECEIVER_STATUS.
		return len(s.Namespaces) == 0 && len(appNS) == 0 && time.Until(deadline) <= 4*time.Second
	}

	ackTimeout := 2500 * time.Millisecond
	if readyTimeout < ackTimeout {
		ackTimeout = readyTimeout
	}
	var rs ReceiverStatus
	resp, err := c.requestWithTimeout(ctx, PlatformReceiverID, NamespaceReceiver, map[string]any{
		"type":  "LAUNCH",
		"appId": appID,
	}, ackTimeout)
	if err != nil {
		if ctx.Err() != nil || !errors.Is(err, errCastRequestTimeout) {
			return ReceiverStatus{}, err
		}
		// Fall through to GET_STATUS / RECEIVER_STATUS readiness loop until deadline.
	} else {
		rs = parseReceiverStatusForApp(resp, appID)
	}

	for !isMediaReady(rs) {
		if reason, hasErr := c.getLaunchError(); hasErr {
			if reason != "" {
				return ReceiverStatus{}, fmt.Errorf("cast receiver error: LAUNCH_ERROR (%s)", reason)
			}
			return ReceiverStatus{}, errors.New("cast receiver error: LAUNCH_ERROR")
		}
		if tid := c.getTransportID(); tid != "" {
			rs.TransportID = tid
			c.stateMu.RLock()
			rs.SessionID = c.sessionID
			if len(c.appNamespaces) > 0 {
				rs.Namespaces = append([]string(nil), c.appNamespaces...)
			}
			c.stateMu.RUnlock()
			rs.AppID = appID
			if isMediaReady(rs) {
				break
			}
		}
		statusRemaining := time.Until(deadline)
		if statusRemaining <= 0 {
			if rs.TransportID != "" {
				break
			}
			return ReceiverStatus{}, errors.New("cast receiver launched without transportId")
		}
		attemptTimeout := probeTimeout
		if statusRemaining < attemptTimeout {
			attemptTimeout = statusRemaining
		}
		probeCtx, cancel := context.WithTimeout(ctx, attemptTimeout)
		statusResp, sErr := c.requestWithTimeout(probeCtx, PlatformReceiverID, NamespaceReceiver, map[string]any{
			"type": "GET_STATUS",
		}, attemptTimeout)
		cancel()
		if sErr == nil {
			polled := parseReceiverStatusForApp(statusResp, appID)
			if polled.TransportID != "" {
				rs = polled
				if isMediaReady(rs) {
					break
				}
			}
		} else if ctx.Err() != nil {
			return ReceiverStatus{}, ctx.Err()
		} else if !errors.Is(sErr, context.DeadlineExceeded) && !errors.Is(sErr, errCastRequestTimeout) {
			return ReceiverStatus{}, sErr
		}
		if reason, hasErr := c.getLaunchError(); hasErr {
			if reason != "" {
				return ReceiverStatus{}, fmt.Errorf("cast receiver error: LAUNCH_ERROR (%s)", reason)
			}
			return ReceiverStatus{}, errors.New("cast receiver error: LAUNCH_ERROR")
		}
		if tid := c.getTransportID(); tid != "" {
			rs.TransportID = tid
			c.stateMu.RLock()
			rs.SessionID = c.sessionID
			if len(c.appNamespaces) > 0 {
				rs.Namespaces = append([]string(nil), c.appNamespaces...)
			}
			c.stateMu.RUnlock()
			rs.AppID = appID
			if isMediaReady(rs) {
				break
			}
		}
		remaining := time.Until(deadline)
		if remaining <= 0 {
			if rs.TransportID != "" {
				break
			}
			return ReceiverStatus{}, errors.New("cast receiver launched without transportId")
		}
		waitDur := retryDelay
		if remaining < waitDur {
			waitDur = remaining
		}
		timer := time.NewTimer(waitDur)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ReceiverStatus{}, ctx.Err()
		case <-c.stopCh:
			timer.Stop()
			return ReceiverStatus{}, errors.New("cast connection closed")
		case <-c.statusCh:
			timer.Stop()
		case <-timer.C:
		}
	}

	if rs.TransportID == "" {
		return ReceiverStatus{}, errors.New("cast receiver launched without transportId")
	}

	c.stateMu.Lock()
	c.transportID = rs.TransportID
	c.sessionID = rs.SessionID
	c.stateMu.Unlock()

	// Open the virtual connection once (reopening only if the receiver sent CLOSE)
	// and wait until the media namespace responds to GET_STATUS (or emits MEDIA_STATUS).
	for {
		remaining := time.Until(deadline)
		if remaining <= 0 {
			return ReceiverStatus{}, fmt.Errorf("timed out waiting for cast receiver %s media channel", appID)
		}
		if err := c.ensureChannelConnected(rs.TransportID); err != nil {
			return ReceiverStatus{}, fmt.Errorf("connect transport %s: %w", rs.TransportID, err)
		}
		c.stateMu.RLock()
		sawMedia := c.sawMediaMsg
		c.stateMu.RUnlock()
		if sawMedia {
			return rs, nil
		}
		attemptTimeout := probeTimeout
		if remaining < attemptTimeout {
			attemptTimeout = remaining
		}
		probeCtx, cancel := context.WithTimeout(ctx, attemptTimeout)
		_, probeErr := c.requestWithTimeout(probeCtx, rs.TransportID, NamespaceMedia, map[string]any{"type": "GET_STATUS", "options": 3}, attemptTimeout)
		cancel()
		if probeErr == nil {
			return rs, nil
		}
		c.stateMu.RLock()
		sawMedia = c.sawMediaMsg
		c.stateMu.RUnlock()
		if sawMedia {
			return rs, nil
		}
		if ctx.Err() != nil {
			return ReceiverStatus{}, ctx.Err()
		}
		if !errors.Is(probeErr, context.DeadlineExceeded) && !errors.Is(probeErr, errCastRequestTimeout) {
			return ReceiverStatus{}, probeErr
		}
		afterRemaining := time.Until(deadline)
		if afterRemaining <= 0 {
			return ReceiverStatus{}, fmt.Errorf("timed out waiting for cast receiver %s media channel", appID)
		}
		waitDur := retryDelay
		if afterRemaining < waitDur {
			waitDur = afterRemaining
		}
		timer := time.NewTimer(waitDur)
		select {
		case <-ctx.Done():
			timer.Stop()
			return ReceiverStatus{}, ctx.Err()
		case <-c.stopCh:
			timer.Stop()
			return ReceiverStatus{}, errors.New("cast connection closed")
		case <-c.statusCh:
			timer.Stop()
		case <-timer.C:
		}
	}
}

func (c *Client) loadRequest(ctx context.Context, tid string, payload map[string]any) (MediaStatus, error) {
	loadCh := make(chan map[string]any, 1)
	prevSess := c.getMediaSessionID()
	c.pendMu.Lock()
	c.pendingLoadCh = loadCh
	c.pendingLoadPrevSess = prevSess
	c.pendMu.Unlock()
	defer func() {
		c.pendMu.Lock()
		if c.pendingLoadCh == loadCh {
			c.pendingLoadCh = nil
		}
		c.pendMu.Unlock()
	}()

	type reqResult struct {
		resp map[string]any
		err  error
	}
	reqCtx, cancelReq := context.WithCancel(ctx)
	defer cancelReq()
	resCh := make(chan reqResult, 1)
	go func() {
		resp, err := c.request(reqCtx, tid, NamespaceMedia, payload)
		resCh <- reqResult{resp: resp, err: err}
	}()

	var resp map[string]any
	select {
	case res := <-resCh:
		if res.err != nil {
			return MediaStatus{}, res.err
		}
		resp = res.resp
	case statusBody, ok := <-loadCh:
		if !ok {
			return MediaStatus{}, errors.New("cast connection closed")
		}
		resp = statusBody
	}
	ms := parseMediaStatus(resp)
	c.setMediaSessionID(ms.MediaSessionID)
	return ms, nil
}

func (c *Client) Load(ctx context.Context, media MediaInformation, currentTime float64, activeTrackIDs []int) (MediaStatus, error) {
	tid := c.getTransportID()
	if tid == "" {
		return MediaStatus{}, errors.New("no active receiver transport")
	}
	payload := map[string]any{
		"type":        "LOAD",
		"autoplay":    true,
		"currentTime": currentTime,
		"media":       media,
	}
	if len(media.CustomData) > 0 {
		payload["customData"] = media.CustomData
	}
	if len(activeTrackIDs) > 0 {
		payload["activeTrackIds"] = activeTrackIDs
	}
	return c.loadRequest(ctx, tid, payload)
}

func (c *Client) QueueLoadAssigned(ctx context.Context, items []QueueItem, startIndex int) (MediaStatus, []int, error) {
	tid := c.getTransportID()
	if tid == "" {
		return MediaStatus{}, nil, errors.New("no active receiver transport")
	}
	fullPayload := map[string]any{
		"type":       "QUEUE_LOAD",
		"items":      items,
		"startIndex": startIndex,
		"repeatMode": "REPEAT_OFF",
	}
	if fullBytes, err := json.Marshal(fullPayload); err == nil && len(fullBytes) <= 42*1024 {
		ms, err := c.loadRequest(ctx, tid, fullPayload)
		if err != nil {
			return MediaStatus{}, nil, err
		}
		assignedStart := ms.CurrentItemID
		if assignedStart <= 0 {
			assignedStart = ms.LoadingItemID
		}
		if assignedStart <= 0 {
			assignedStart = startIndex + 1
		}
		baseID := assignedStart - startIndex
		assignedIDs := make([]int, len(items))
		for i := range items {
			assignedIDs[i] = baseID + i
		}
		return ms, assignedIDs, nil
	}

	// Large multi-track read-along books exceed CastV2's 64KB outgoing frame limit;
	// load the window containing startIndex first, then append/prepend chunks via QUEUE_INSERT.
	const maxChunkItems = 20
	const maxChunkBytes = 36 * 1024
	type chunkRange struct{ start, end int }
	var chunks []chunkRange
	for cursor := 0; cursor < len(items); {
		end := cursor
		for end < len(items) && (end-cursor) < maxChunkItems {
			candidate := items[cursor : end+1]
			encoded, err := json.Marshal(map[string]any{
				"type":           "QUEUE_INSERT",
				"mediaSessionId": 999999,
				"insertBefore":   999999,
				"items":          candidate,
			})
			if err == nil && end > cursor && len(encoded) > maxChunkBytes {
				break
			}
			end++
		}
		chunks = append(chunks, chunkRange{start: cursor, end: end})
		cursor = end
	}

	startChunkIdx := 0
	for i, ch := range chunks {
		if startIndex >= ch.start && startIndex < ch.end {
			startChunkIdx = i
			break
		}
	}
	win := chunks[startChunkIdx]
	localStart := startIndex - win.start

	ms, err := c.loadRequest(ctx, tid, map[string]any{
		"type":       "QUEUE_LOAD",
		"items":      items[win.start:win.end],
		"startIndex": localStart,
		"repeatMode": "REPEAT_OFF",
	})
	if err != nil {
		return MediaStatus{}, nil, err
	}
	assignedStart := ms.CurrentItemID
	if assignedStart <= 0 {
		assignedStart = ms.LoadingItemID
	}
	if assignedStart <= 0 {
		assignedStart = localStart + 1
	}
	baseID := assignedStart - localStart

	assignedIDs := make([]int, len(items))
	for i := win.start; i < win.end; i++ {
		assignedIDs[i] = baseID + (i - win.start)
	}
	nextID := baseID + (win.end - win.start)

	if c.getMediaSessionID() <= 0 {
		_, _ = c.GetMediaStatus(ctx)
	}

	insertChunk := func(chunk []QueueItem, insertBefore int) error {
		cmd := map[string]any{
			"type":           "QUEUE_INSERT",
			"mediaSessionId": c.getMediaSessionID(),
			"items":          chunk,
		}
		if insertBefore > 0 {
			cmd["insertBefore"] = insertBefore
		}
		_, err := c.request(ctx, tid, NamespaceMedia, cmd)
		if err != nil && (strings.Contains(err.Error(), "INVALID_MEDIA_SESSION_ID") || strings.Contains(err.Error(), "INVALID_PLAYER_STATE")) {
			timer := time.NewTimer(300 * time.Millisecond)
			select {
			case <-ctx.Done():
				timer.Stop()
				return ctx.Err()
			case <-timer.C:
			}
			_, _ = c.GetMediaStatus(ctx)
			cmd["mediaSessionId"] = c.getMediaSessionID()
			_, err = c.request(ctx, tid, NamespaceMedia, cmd)
		}
		return err
	}

	for cIdx := startChunkIdx + 1; cIdx < len(chunks); cIdx++ {
		ch := chunks[cIdx]
		if err := insertChunk(items[ch.start:ch.end], 0); err != nil {
			return ms, assignedIDs, err
		}
		for i := ch.start; i < ch.end; i++ {
			assignedIDs[i] = nextID
			nextID++
		}
	}
	for cIdx := 0; cIdx < startChunkIdx; cIdx++ {
		ch := chunks[cIdx]
		if err := insertChunk(items[ch.start:ch.end], baseID); err != nil {
			return ms, assignedIDs, err
		}
		for i := ch.start; i < ch.end; i++ {
			assignedIDs[i] = nextID
			nextID++
		}
	}
	return ms, assignedIDs, nil
}

func (c *Client) QueueLoad(ctx context.Context, items []QueueItem, startIndex int) (MediaStatus, error) {
	ms, _, err := c.QueueLoadAssigned(ctx, items, startIndex)
	return ms, err
}

func (c *Client) Play(ctx context.Context) (MediaStatus, error) {
	return c.mediaCommand(ctx, map[string]any{"type": "PLAY"})
}

func (c *Client) Pause(ctx context.Context) (MediaStatus, error) {
	return c.mediaCommand(ctx, map[string]any{"type": "PAUSE"})
}

func (c *Client) Stop(ctx context.Context) error {
	tid := c.getTransportID()
	if tid == "" {
		return nil
	}
	if c.getMediaSessionID() > 0 {
		_, _ = c.mediaCommand(ctx, map[string]any{"type": "STOP"})
	}
	c.stateMu.RLock()
	sid := c.sessionID
	c.stateMu.RUnlock()
	if sid != "" {
		_, _ = c.request(ctx, PlatformReceiverID, NamespaceReceiver, map[string]any{
			"type":      "STOP",
			"sessionId": sid,
		})
	}
	return nil
}

func (c *Client) Seek(ctx context.Context, positionSeconds float64) (MediaStatus, error) {
	return c.mediaCommand(ctx, map[string]any{
		"type":        "SEEK",
		"currentTime": positionSeconds,
	})
}

func (c *Client) QueueJump(ctx context.Context, itemID int, trackTime float64) (MediaStatus, error) {
	clamped := trackTime
	if clamped < 0 {
		clamped = 0
	}
	ms, err := c.mediaCommand(ctx, map[string]any{
		"type":          "QUEUE_UPDATE",
		"currentItemId": itemID,
		"currentTime":   clamped,
	})
	if err != nil {
		return MediaStatus{}, err
	}
	if !ms.IsLoading() && ms.CurrentItemID == itemID && clamped > 0 && math.Abs(ms.CurrentTime-clamped) > 0.25 {
		return c.Seek(ctx, clamped)
	}
	return ms, nil
}

func (c *Client) SetPlaybackRate(ctx context.Context, rate float64) (MediaStatus, error) {
	return c.mediaCommand(ctx, map[string]any{
		"type":         "SET_PLAYBACK_RATE",
		"playbackRate": rate,
	})
}

func (c *Client) EditTracksInfo(ctx context.Context, activeTrackIDs []int) (MediaStatus, error) {
	if activeTrackIDs == nil {
		activeTrackIDs = []int{}
	}
	return c.mediaCommand(ctx, map[string]any{
		"type":           "EDIT_TRACKS_INFO",
		"activeTrackIds": activeTrackIDs,
	})
}

func (c *Client) GetMediaStatus(ctx context.Context) (MediaStatus, error) {
	tid := c.getTransportID()
	if tid == "" {
		return MediaStatus{}, errors.New("no active receiver transport")
	}
	resp, err := c.request(ctx, tid, NamespaceMedia, map[string]any{
		"type":    "GET_STATUS",
		"options": 3,
	})
	if err != nil {
		return MediaStatus{}, err
	}
	ms := parseMediaStatus(resp)
	if ms.MediaSessionID > 0 {
		c.setMediaSessionID(ms.MediaSessionID)
	}
	return ms, nil
}

func (c *Client) SetVolume(ctx context.Context, level *float64, muted *bool) (ReceiverStatus, error) {
	vol := map[string]any{}
	if level != nil {
		v := *level
		if v < 0 {
			v = 0
		}
		if v > 1 {
			v = 1
		}
		vol["level"] = v
	}
	if muted != nil {
		vol["muted"] = *muted
	}
	resp, err := c.request(ctx, PlatformReceiverID, NamespaceReceiver, map[string]any{
		"type":   "SET_VOLUME",
		"volume": vol,
	})
	if err != nil {
		return ReceiverStatus{}, err
	}
	return parseReceiverStatus(resp), nil
}

func (c *Client) mediaCommand(ctx context.Context, payload map[string]any) (MediaStatus, error) {
	tid := c.getTransportID()
	msid := c.getMediaSessionID()
	if tid == "" || msid <= 0 {
		return MediaStatus{}, errors.New("no active media session")
	}
	payload["mediaSessionId"] = msid
	resp, err := c.request(ctx, tid, NamespaceMedia, payload)
	if err != nil {
		return MediaStatus{}, err
	}
	ms := parseMediaStatus(resp)
	if ms.MediaSessionID > 0 {
		c.setMediaSessionID(ms.MediaSessionID)
	}
	return ms, nil
}

func (c *Client) request(ctx context.Context, dest, ns string, payload map[string]any) (map[string]any, error) {
	return c.requestWithTimeout(ctx, dest, ns, payload, 20*time.Second)
}

func (c *Client) requestWithTimeout(ctx context.Context, dest, ns string, payload map[string]any, timeout time.Duration) (map[string]any, error) {
	if timeout <= 0 {
		timeout = 20 * time.Second
	}
	reqID := c.reqSeq.Add(1)
	payload["requestId"] = reqID

	ch := make(chan map[string]any, 1)
	c.pendMu.Lock()
	c.pending[reqID] = ch
	c.pendMu.Unlock()

	defer func() {
		c.pendMu.Lock()
		delete(c.pending, reqID)
		c.pendMu.Unlock()
	}()

	if err := c.sendJSON(dest, ns, payload); err != nil {
		return nil, err
	}

	timer := time.NewTimer(timeout)
	defer timer.Stop()

	select {
	case resp, ok := <-ch:
		if !ok {
			return nil, errors.New("cast connection closed")
		}
		if t, _ := resp["type"].(string); t == "LOAD_FAILED" || t == "INVALID_REQUEST" || t == "INVALID_PLAYER_STATE" || t == "LAUNCH_ERROR" {
			if reason, _ := resp["reason"].(string); reason != "" {
				return nil, fmt.Errorf("cast receiver error: %s (%s)", t, reason)
			}
			return nil, fmt.Errorf("cast receiver error: %s", t)
		}
		return resp, nil
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-c.stopCh:
		return nil, errors.New("cast connection closed")
	case <-timer.C:
		return nil, fmt.Errorf("cast request %d: %w", reqID, errCastRequestTimeout)
	}
}

func (c *Client) sendJSON(dest, ns string, payload map[string]any) error {
	raw, err := json.Marshal(payload)
	if err != nil {
		return err
	}
	msg := &CastMessage{
		ProtocolVersion: ProtocolVersionCastV2,
		SourceID:        c.senderID,
		DestinationID:   dest,
		Namespace:       ns,
		PayloadType:     PayloadTypeString,
		PayloadUTF8:     string(raw),
	}
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	return WriteFrame(c.conn, msg)
}

func (c *Client) readLoop() {
	for {
		msg, err := ReadFrame(c.conn)
		if err != nil {
			c.stateMu.RLock()
			alreadyClosed := c.closed
			c.stateMu.RUnlock()
			_ = c.Close()
			if !alreadyClosed && c.callbacks.OnDisconnect != nil {
				c.callbacks.OnDisconnect(err)
			}
			return
		}
		if msg.PayloadType != PayloadTypeString || msg.PayloadUTF8 == "" {
			continue
		}

		var body map[string]any
		if err := json.Unmarshal([]byte(msg.PayloadUTF8), &body); err != nil {
			continue
		}
		msgType, _ := body["type"].(string)

		switch msg.Namespace {
		case NamespaceHeartbeat:
			if msgType == "PING" {
				_ = c.sendJSON(msg.SourceID, NamespaceHeartbeat, map[string]any{"type": "PONG"})
			} else if msgType == "PONG" {
				c.lastPong.Store(time.Now().UnixNano())
			}
			continue
		case NamespaceConnection:
			if msgType == "CLOSE" {
				c.stateMu.Lock()
				delete(c.openChannels, msg.SourceID)
				isTransport := msg.SourceID == c.transportID
				c.stateMu.Unlock()
				if isTransport {
					select {
					case c.statusCh <- struct{}{}:
					default:
					}
				}
			}
			continue
		case NamespaceReceiver:
			if msgType == "RECEIVER_STATUS" {
				c.stateMu.RLock()
				targetApp := c.launchedAppID
				c.stateMu.RUnlock()
				rs := parseReceiverStatusForApp(body, targetApp)
				if targetApp != "" && rs.TransportID != "" {
					c.stateMu.Lock()
					if c.transportID != "" && c.transportID != rs.TransportID {
						delete(c.openChannels, c.transportID)
					}
					c.transportID = rs.TransportID
					c.sessionID = rs.SessionID
					c.appNamespaces = rs.Namespaces
					c.stateMu.Unlock()
				}
				select {
				case c.statusCh <- struct{}{}:
				default:
				}
				if c.callbacks.OnReceiverStatus != nil {
					c.callbacks.OnReceiverStatus(rs)
				}
			} else if msgType == "LAUNCH_ERROR" {
				reason, _ := body["reason"].(string)
				c.stateMu.Lock()
				c.launchErrReason = reason
				c.hasLaunchErr = true
				c.stateMu.Unlock()
				select {
				case c.statusCh <- struct{}{}:
				default:
				}
			} else if msgType == "LAUNCH_STATUS" {
				rawStatus, _ := body["status"].(string)
				status := strings.TrimSpace(rawStatus)
				switch strings.ToUpper(status) {
				case "USER_NOT_ALLOWED", "NOT_ALLOWED", "CANCELLED", "CANCELED", "LAUNCH_ERROR", "ERROR":
					c.stateMu.Lock()
					c.launchErrReason = status
					c.hasLaunchErr = true
					c.stateMu.Unlock()
					select {
					case c.statusCh <- struct{}{}:
					default:
					}
					body["type"] = "LAUNCH_ERROR"
					body["reason"] = status
				}
			}
		case NamespaceMedia:
			c.stateMu.Lock()
			tid := c.transportID
			if tid == "" || msg.SourceID == tid {
				c.sawMediaMsg = true
			}
			c.stateMu.Unlock()
			if tid == "" || msg.SourceID == tid {
				select {
				case c.statusCh <- struct{}{}:
				default:
				}
			}
			if msgType == "MEDIA_STATUS" {
				ms := parseMediaStatus(body)
				if ms.MediaSessionID > 0 {
					c.setMediaSessionID(ms.MediaSessionID)
				}
				c.pendMu.Lock()
				loadCh := c.pendingLoadCh
				prevSess := c.pendingLoadPrevSess
				if loadCh != nil {
					isNewSession := ms.MediaSessionID > 0 && (prevSess <= 0 || ms.MediaSessionID != prevSess)
					isActiveOrLoading := ms.IsLoading() ||
						strings.EqualFold(ms.PlayerState, "PLAYING") ||
						strings.EqualFold(ms.PlayerState, "BUFFERING") ||
						strings.EqualFold(ms.PlayerState, "PAUSED")
					if isNewSession && isActiveOrLoading {
						select {
						case loadCh <- body:
							c.pendingLoadCh = nil
						default:
						}
					}
				}
				c.pendMu.Unlock()
				if c.callbacks.OnMediaStatus != nil {
					c.callbacks.OnMediaStatus(ms)
				}
			}
		}

		corrID := int64(0)
		if rid, ok := body["requestId"].(float64); ok && rid > 0 {
			corrID = int64(rid)
		} else if launchRid, ok := body["launchRequestId"].(float64); ok && launchRid > 0 {
			corrID = int64(launchRid)
		}
		if corrID > 0 {
			c.pendMu.Lock()
			if ch, exists := c.pending[corrID]; exists {
				select {
				case ch <- body:
				default:
				}
			}
			c.pendMu.Unlock()
		}
	}
}

func (c *Client) heartbeatLoop() {
	ticker := time.NewTicker(5 * time.Second)
	defer ticker.Stop()
	for {
		select {
		case <-c.stopCh:
			return
		case <-ticker.C:
			if time.Since(time.Unix(0, c.lastPong.Load())) > 15*time.Second {
				_ = c.Close()
				if c.callbacks.OnDisconnect != nil {
					c.callbacks.OnDisconnect(errors.New("cast heartbeat timeout"))
				}
				return
			}
			_ = c.sendJSON(PlatformReceiverID, NamespaceHeartbeat, map[string]any{"type": "PING"})
		}
	}
}

func (c *Client) getTransportID() string {
	c.stateMu.RLock()
	defer c.stateMu.RUnlock()
	return c.transportID
}

func (c *Client) getMediaSessionID() int {
	c.stateMu.RLock()
	defer c.stateMu.RUnlock()
	return c.mediaSessID
}

func (c *Client) setMediaSessionID(id int) {
	if id <= 0 {
		return
	}
	c.stateMu.Lock()
	c.mediaSessID = id
	c.stateMu.Unlock()
}

func parseReceiverStatus(body map[string]any) ReceiverStatus {
	return parseReceiverStatusForApp(body, "")
}

func parseReceiverStatusForApp(body map[string]any, targetAppID string) ReceiverStatus {
	var rs ReceiverStatus
	status, _ := body["status"].(map[string]any)
	if status == nil {
		return rs
	}
	if vol, _ := status["volume"].(map[string]any); vol != nil {
		if lvl, ok := vol["level"].(float64); ok {
			rs.Volume = lvl
		}
		if muted, ok := vol["muted"].(bool); ok {
			rs.Muted = muted
		}
	}
	if apps, _ := status["applications"].([]any); len(apps) > 0 {
		var selected map[string]any
		if targetAppID != "" {
			for _, raw := range apps {
				if app, _ := raw.(map[string]any); app != nil {
					if id, _ := app["appId"].(string); strings.EqualFold(id, targetAppID) {
						selected = app
						break
					}
				}
			}
		} else {
			selected, _ = apps[0].(map[string]any)
		}
		if selected != nil {
			rs.SessionID, _ = selected["sessionId"].(string)
			rs.TransportID, _ = selected["transportId"].(string)
			rs.AppID, _ = selected["appId"].(string)
			if rawNamespaces, _ := selected["namespaces"].([]any); len(rawNamespaces) > 0 {
				for _, raw := range rawNamespaces {
					if nsMap, _ := raw.(map[string]any); nsMap != nil {
						if name, _ := nsMap["name"].(string); name != "" {
							rs.Namespaces = append(rs.Namespaces, name)
						}
					}
				}
			}
		}
	}
	return rs
}

func parseMediaStatus(body map[string]any) MediaStatus {
	var ms MediaStatus
	statuses, _ := body["status"].([]any)
	if len(statuses) == 0 {
		return ms
	}
	entry, _ := statuses[0].(map[string]any)
	if entry == nil {
		return ms
	}
	if v, ok := entry["mediaSessionId"].(float64); ok {
		ms.MediaSessionID = int(v)
	}
	ms.PlayerState, _ = entry["playerState"].(string)
	ms.IdleReason, _ = entry["idleReason"].(string)
	if v, ok := entry["currentTime"].(float64); ok {
		ms.CurrentTime = v
	}
	if v, ok := entry["playbackRate"].(float64); ok && v > 0 {
		ms.PlaybackRate = v
	} else {
		ms.PlaybackRate = 1.0
	}
	if v, ok := entry["currentItemId"].(float64); ok {
		ms.CurrentItemID = int(v)
	}
	if v, ok := entry["loadingItemId"].(float64); ok {
		ms.LoadingItemID = int(v)
	}
	if ext, _ := entry["extendedStatus"].(map[string]any); ext != nil {
		ms.ExtendedPlayerState, _ = ext["playerState"].(string)
	}
	if media, _ := entry["media"].(map[string]any); media != nil {
		if d, ok := media["duration"].(float64); ok {
			ms.Duration = d
		}
	}
	if ids, _ := entry["activeTrackIds"].([]any); len(ids) > 0 {
		for _, raw := range ids {
			if n, ok := raw.(float64); ok {
				ms.ActiveTrackIDs = append(ms.ActiveTrackIDs, int(n))
			}
		}
	}
	return ms
}
