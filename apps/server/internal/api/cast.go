package api

import (
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"net/http"

	"github.com/shelfd/shelfd/internal/cast"
)

type CastHandler struct {
	manager     cast.Manager
	configStore *cast.ConfigStore
	host        string
	port        int
	logger      *slog.Logger
}

func NewCastHandler(manager cast.Manager, logger *slog.Logger) *CastHandler {
	if logger == nil {
		logger = slog.Default()
	}
	return &CastHandler{
		manager: manager,
		logger:  logger,
	}
}

func (h *CastHandler) SetConfigOptions(store *cast.ConfigStore, host string, port int) {
	h.configStore = store
	h.host = host
	h.port = port
}

func (h *CastHandler) currentReceiverConfig() cast.ReceiverConfigSnapshot {
	if h.manager != nil {
		return h.manager.ReceiverConfig()
	}
	if h.configStore != nil {
		return h.configStore.Snapshot()
	}
	return cast.ReceiverConfigSnapshot{
		EffectiveAppID: cast.DefaultMediaReceiverAppID,
		DefaultAppID:   cast.DefaultMediaReceiverAppID,
	}
}

func (h *CastHandler) writeCastConfig(w http.ResponseWriter, r *http.Request, cfg cast.ReceiverConfigSnapshot) {
	receiverURL := resolveExternalOrigin(r, h.host, h.port) + "/cast/receiver/"
	writeJSON(w, http.StatusOK, map[string]any{
		"receiver_app_id":            cfg.ReceiverAppID,
		"env_receiver_app_id":        cfg.EnvReceiverAppID,
		"effective_app_id":           cfg.EffectiveAppID,
		"default_app_id":             cfg.DefaultAppID,
		"custom_receiver_configured": cfg.CustomReceiverConfigured,
		"receiver_url":               receiverURL,
	})
}

func (h *CastHandler) GetConfig(w http.ResponseWriter, r *http.Request) {
	h.writeCastConfig(w, r, h.currentReceiverConfig())
}

func (h *CastHandler) UpdateConfig(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil && h.configStore == nil {
		writeJSONError(w, http.StatusServiceUnavailable, "Chromecast casting is disabled")
		return
	}
	var req struct {
		ReceiverAppID string `json:"receiver_app_id"`
	}
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSONError(w, http.StatusBadRequest, "Invalid JSON request body")
		return
	}

	var (
		cfg cast.ReceiverConfigSnapshot
		err error
	)
	if h.manager != nil {
		cfg, err = h.manager.SetReceiverAppID(req.ReceiverAppID)
	} else {
		cfg, err = h.configStore.SetReceiverAppID(req.ReceiverAppID)
	}
	if errors.Is(err, cast.ErrInvalidReceiverAppID) {
		writeJSONError(w, http.StatusBadRequest, err.Error())
		return
	}
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, fmt.Sprintf("Failed to update cast config: %v", err))
		return
	}
	h.writeCastConfig(w, r, cfg)
}

func (h *CastHandler) ListDevices(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil {
		writeJSON(w, http.StatusOK, map[string]any{"devices": []cast.Device{}})
		return
	}
	refresh := r.URL.Query().Get("refresh") == "true" || r.URL.Query().Get("refresh") == "1"
	devices, err := h.manager.ListDevices(r.Context(), refresh)
	if err != nil {
		writeJSONError(w, http.StatusInternalServerError, fmt.Sprintf("Failed to discover cast devices: %v", err))
		return
	}
	if devices == nil {
		devices = []cast.Device{}
	}
	writeJSON(w, http.StatusOK, map[string]any{"devices": devices})
}

func (h *CastHandler) GetSession(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil {
		writeJSON(w, http.StatusOK, map[string]any{"session": nil})
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"session": h.manager.CurrentSession()})
}

func (h *CastHandler) StartSession(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil {
		writeJSONError(w, http.StatusServiceUnavailable, "Chromecast casting is disabled")
		return
	}
	user := CurrentUser(r.Context())
	if user == nil {
		writeJSONError(w, http.StatusUnauthorized, "Authentication required")
		return
	}

	var req cast.StartSessionRequest
	if err := json.NewDecoder(r.Body).Decode(&req); err != nil {
		writeJSONError(w, http.StatusBadRequest, "Invalid JSON request body")
		return
	}
	req.UserID = user.ID
	req.Username = user.Username
	req.RequestOrigin = resolveExternalOrigin(r, h.host, h.port)

	snap, err := h.manager.StartSession(r.Context(), req)
	if errors.Is(err, cast.ErrDeviceNotFound) {
		writeJSONError(w, http.StatusNotFound, "Cast device not found")
		return
	}
	if errors.Is(err, cast.ErrBookNotFound) {
		writeJSONError(w, http.StatusNotFound, "Book not found")
		return
	}
	if err != nil {
		writeJSONError(w, http.StatusBadGateway, fmt.Sprintf("Failed to start cast session: %v", err))
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{"session": snap})
}

func (h *CastHandler) ControlSession(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil {
		writeJSONError(w, http.StatusServiceUnavailable, "Chromecast casting is disabled")
		return
	}

	var cmd cast.ControlCommand
	if err := json.NewDecoder(r.Body).Decode(&cmd); err != nil {
		writeJSONError(w, http.StatusBadRequest, "Invalid JSON request body")
		return
	}

	snap, err := h.manager.Control(r.Context(), cmd)
	if errors.Is(err, cast.ErrNoActiveSession) {
		writeJSONError(w, http.StatusNotFound, "No active cast session")
		return
	}
	if err != nil {
		writeJSONError(w, http.StatusBadRequest, fmt.Sprintf("Cast control failed: %v", err))
		return
	}

	writeJSON(w, http.StatusOK, map[string]any{"session": snap})
}

func (h *CastHandler) StopSession(w http.ResponseWriter, r *http.Request) {
	if h.manager == nil {
		writeJSON(w, http.StatusOK, map[string]any{"stopped": true})
		return
	}
	if err := h.manager.StopSession(r.Context()); err != nil {
		writeJSONError(w, http.StatusInternalServerError, fmt.Sprintf("Failed to stop cast session: %v", err))
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"stopped": true})
}
