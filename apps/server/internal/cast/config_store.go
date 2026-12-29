package cast

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
)

var (
	// ErrInvalidReceiverAppID indicates a malformed Google Cast receiver application ID.
	ErrInvalidReceiverAppID = errors.New("invalid cast receiver app ID (expected 4-32 alphanumeric, underscore, or hyphen characters)")

	receiverAppIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{4,32}$`)
)

const castSettingsFilename = "cast_settings.json"

type persistedCastSettings struct {
	ReceiverAppID string `json:"receiver_app_id"`
	HasOverride   bool   `json:"has_override"`
}

// ConfigStore persists runtime Google Cast receiver settings under <dataDir>/cast_settings.json.
type ConfigStore struct {
	dataDir          string
	envReceiverAppID string

	mu            sync.RWMutex
	overrideAppID string
	hasOverride   bool
}

// NewConfigStore creates a thread-safe ConfigStore seeded from envReceiverAppID and loaded from disk if present.
func NewConfigStore(dataDir, envReceiverAppID string) *ConfigStore {
	s := &ConfigStore{
		dataDir:          strings.TrimSpace(dataDir),
		envReceiverAppID: strings.TrimSpace(envReceiverAppID),
	}
	s.loadFromDisk()
	return s
}

func (s *ConfigStore) settingsPath() string {
	if s.dataDir == "" {
		return ""
	}
	return filepath.Join(s.dataDir, castSettingsFilename)
}

func (s *ConfigStore) loadFromDisk() {
	p := s.settingsPath()
	if p == "" {
		return
	}
	raw, err := os.ReadFile(p)
	if err != nil {
		return
	}
	var saved persistedCastSettings
	if err := json.Unmarshal(raw, &saved); err != nil {
		return
	}
	s.mu.Lock()
	s.overrideAppID = strings.TrimSpace(saved.ReceiverAppID)
	s.hasOverride = saved.HasOverride
	s.mu.Unlock()
}

// Snapshot returns the current effective Cast receiver configuration.
func (s *ConfigStore) Snapshot() ReceiverConfigSnapshot {
	s.mu.RLock()
	hasOverride := s.hasOverride
	overrideVal := s.overrideAppID
	envVal := s.envReceiverAppID
	s.mu.RUnlock()

	configured := envVal
	if hasOverride {
		configured = overrideVal
	}
	effective := DefaultMediaReceiverAppID
	if configured != "" {
		effective = configured
	}
	customConfigured := configured != "" && !strings.EqualFold(configured, DefaultMediaReceiverAppID)

	return ReceiverConfigSnapshot{
		ReceiverAppID:            configured,
		EnvReceiverAppID:         envVal,
		EffectiveAppID:           effective,
		DefaultAppID:             DefaultMediaReceiverAppID,
		CustomReceiverConfigured: customConfigured,
	}
}

// SetReceiverAppID validates and atomically persists a custom Cast Receiver App ID.
// Passing an empty string saves an explicit override that falls back to CC1AD845.
func (s *ConfigStore) SetReceiverAppID(appID string) (ReceiverConfigSnapshot, error) {
	trimmed := strings.TrimSpace(appID)
	if trimmed != "" && !receiverAppIDPattern.MatchString(trimmed) {
		return ReceiverConfigSnapshot{}, ErrInvalidReceiverAppID
	}

	if p := s.settingsPath(); p != "" {
		if err := os.MkdirAll(s.dataDir, 0o755); err != nil {
			return ReceiverConfigSnapshot{}, fmt.Errorf("create data dir for cast settings: %w", err)
		}
		payload, err := json.MarshalIndent(persistedCastSettings{
			ReceiverAppID: trimmed,
			HasOverride:   true,
		}, "", "  ")
		if err != nil {
			return ReceiverConfigSnapshot{}, fmt.Errorf("encode cast settings: %w", err)
		}
		tmpPath := p + ".tmp"
		if err := os.WriteFile(tmpPath, append(payload, '\n'), 0o600); err != nil {
			return ReceiverConfigSnapshot{}, fmt.Errorf("write temp cast settings: %w", err)
		}
		if err := os.Rename(tmpPath, p); err != nil {
			_ = os.Remove(tmpPath)
			return ReceiverConfigSnapshot{}, fmt.Errorf("persist cast settings: %w", err)
		}
	}

	s.mu.Lock()
	s.overrideAppID = trimmed
	s.hasOverride = true
	s.mu.Unlock()

	return s.Snapshot(), nil
}
