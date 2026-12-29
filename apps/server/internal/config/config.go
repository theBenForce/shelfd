package config

import (
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"

	"gopkg.in/yaml.v3"
)

// Config represents the Shelfd server configuration matching TECHNICAL_DESIGN_DOCUMENT.md.
type Config struct {
	Server   ServerConfig   `yaml:"server"`
	Database DatabaseConfig `yaml:"database"`
	Storage  StorageConfig  `yaml:"storage"`
	AI       AIConfig       `yaml:"ai"`
	MCP      MCPConfig      `yaml:"mcp"`
	Plugins  PluginsConfig  `yaml:"plugins"`
	Cache    CacheConfig    `yaml:"cache"`
	Auth     AuthConfig     `yaml:"auth"`
	Logging  LoggingConfig  `yaml:"logging"`
	Cast     CastConfig     `yaml:"cast"`
}



type ServerConfig struct {
	Host      string `yaml:"host"`
	Port      int    `yaml:"port"`
	JWTSecret string `yaml:"jwt_secret"`
	WebDir    string `yaml:"web_dir"`
}

type DatabaseConfig struct {
	Type     string         `yaml:"type"` // "sqlite" or "postgres"
	SQLite   SQLiteConfig   `yaml:"sqlite"`
	Postgres PostgresConfig `yaml:"postgres"`
}

type SQLiteConfig struct {
	Path string `yaml:"path"`
}

type PostgresConfig struct {
	DSN string `yaml:"dsn"`
}

const DefaultMaxUploadBytes int64 = 2 * 1024 * 1024 * 1024 // 2 GiB

type StorageConfig struct {
	LibraryDir     string `yaml:"library_dir"`
	DataDir        string `yaml:"data_dir"`
	MaxUploadBytes int64  `yaml:"max_upload_bytes,omitempty"`
}

// ResolvedMaxUploadBytes returns the configured upload byte ceiling or DefaultMaxUploadBytes (2 GiB).
func (s StorageConfig) ResolvedMaxUploadBytes() int64 {
	if s.MaxUploadBytes > 0 {
		return s.MaxUploadBytes
	}
	return DefaultMaxUploadBytes
}

// ModelEndpointConfig defines the endpoint, provider, authentication, and model settings for an AI capability.
type ModelEndpointConfig struct {
	Provider       string `yaml:"provider"`
	BaseURL        string `yaml:"base_url"`
	APIKey         string `yaml:"api_key"`
	Model          string `yaml:"model"`
	Dimensions     int    `yaml:"dimensions,omitempty"`
	BatchSize      int    `yaml:"batch_size,omitempty"`
	TimeoutSeconds int    `yaml:"timeout_seconds,omitempty"`
}

func (m ModelEndpointConfig) String() string {
	maskedKey := ""
	if m.APIKey != "" {
		if len(m.APIKey) > 7 {
			maskedKey = m.APIKey[:3] + "****" + m.APIKey[len(m.APIKey)-4:]
		} else {
			maskedKey = "****"
		}
	}
	return fmt.Sprintf("ModelEndpointConfig{Provider:%s, BaseURL:%s, APIKey:%s, Model:%s, Dimensions:%d, BatchSize:%d, TimeoutSeconds:%d}",
		m.Provider, m.BaseURL, maskedKey, m.Model, m.Dimensions, m.BatchSize, m.TimeoutSeconds)
}

// DefaultBaseURLForProvider returns the canonical default URL for known providers.
func DefaultBaseURLForProvider(provider string) string {
	switch strings.ToLower(strings.TrimSpace(provider)) {
	case "ollama":
		return "http://host.docker.internal:11434"
	case "openai":
		return "https://api.openai.com"
	case "google", "gemini":
		return "https://generativelanguage.googleapis.com"
	default:
		return ""
	}
}

// TranscriptionConfig defines settings for speech-to-text audio analysis used to
// generate read-along word highlight timestamps.
type TranscriptionConfig struct {
	Provider       string `yaml:"provider"` // "auto" (default), "openai", or "whisper_cpp"
	BaseURL        string `yaml:"base_url"`
	APIKey         string `yaml:"api_key"`
	Model          string `yaml:"model"`
	Language       string `yaml:"language"`
	TimeoutSeconds int    `yaml:"timeout_seconds,omitempty"`
	BinaryPath     string `yaml:"binary_path,omitempty"`
	ModelsDir      string `yaml:"models_dir,omitempty"`
	Threads        int    `yaml:"threads,omitempty"`
	FFmpegPath     string `yaml:"ffmpeg_path,omitempty"`
}

func (t TranscriptionConfig) String() string {
	maskedKey := ""
	if t.APIKey != "" {
		if len(t.APIKey) > 7 {
			maskedKey = t.APIKey[:3] + "****" + t.APIKey[len(t.APIKey)-4:]
		} else {
			maskedKey = "****"
		}
	}
	return fmt.Sprintf("TranscriptionConfig{Provider:%s, BaseURL:%s, APIKey:%s, Model:%s, Language:%s, TimeoutSeconds:%d, BinaryPath:%s, ModelsDir:%s, Threads:%d, FFmpegPath:%s}",
		t.Provider, t.BaseURL, maskedKey, t.Model, t.Language, t.TimeoutSeconds, t.BinaryPath, t.ModelsDir, t.Threads, t.FFmpegPath)
}

// NormalizeTranscriptionProvider normalizes aliases ("", "whisper.cpp", "local") to canonical provider values.
func NormalizeTranscriptionProvider(raw string) string {
	p := strings.ToLower(strings.TrimSpace(raw))
	switch p {
	case "":
		return "auto"
	case "whisper.cpp", "local":
		return "whisper_cpp"
	default:
		return p
	}
}

type AIConfig struct {
	// Legacy top-level settings (maintained for backward compatibility)
	Provider            string `yaml:"provider"` // "ollama", "openai", or "google" ("gemini")
	BaseURL             string `yaml:"base_url"`
	APIKey              string `yaml:"api_key"`
	EmbeddingModel      string `yaml:"embedding_model"`
	EmbeddingDimensions int    `yaml:"embedding_dimensions"`
	EmbeddingBatchSize  int    `yaml:"embedding_batch_size,omitempty"`
	TimeoutSeconds      int    `yaml:"timeout_seconds,omitempty"`
	ChatModel           string `yaml:"chat_model"`
	SummaryModel        string `yaml:"summary_model"` // Deprecated alias for ChatModel

	// Decoupled endpoint definitions
	Embedder      ModelEndpointConfig `yaml:"embedder"`
	Chat          ModelEndpointConfig `yaml:"chat"`
	Transcription TranscriptionConfig `yaml:"transcription"`
}

type MCPConfig struct {
	Enabled bool   `yaml:"enabled"`
	Path    string `yaml:"path"`
}

// PluginsConfig defines server settings for out-of-process plugins.
type PluginsConfig struct {
	Dir                    string `yaml:"dir"`
	IdleTimeoutSeconds     int    `yaml:"idle_timeout_seconds,omitempty"`
	CatalogCacheTTLSeconds int    `yaml:"catalog_cache_ttl_seconds,omitempty"`
}

// ResolvedDir returns the configured plugins directory or <dataDir>/plugins by default.
func (p PluginsConfig) ResolvedDir(dataDir string) string {
	if d := strings.TrimSpace(p.Dir); d != "" {
		return d
	}
	if strings.TrimSpace(dataDir) != "" {
		return filepath.Join(dataDir, "plugins")
	}
	return "/data/plugins"
}

// ResolvedIdleTimeout returns the inactivity TTL before non-daemon plugins are stopped.
func (p PluginsConfig) ResolvedIdleTimeout() time.Duration {
	if p.IdleTimeoutSeconds > 0 {
		return time.Duration(p.IdleTimeoutSeconds) * time.Second
	}
	return 120 * time.Second
}

// ResolvedCatalogCacheTTL returns the TTL for cached plugin storefront catalog pages.
// Returns 0 when caching is explicitly disabled (CatalogCacheTTLSeconds < 0).
func (p PluginsConfig) ResolvedCatalogCacheTTL() time.Duration {
	if p.CatalogCacheTTLSeconds < 0 {
		return 0
	}
	if p.CatalogCacheTTLSeconds > 0 {
		return time.Duration(p.CatalogCacheTTLSeconds) * time.Second
	}
	return 15 * time.Minute
}

// CacheConfig defines optional external cache settings (defaults to in-memory when RedisURL is empty).
type CacheConfig struct {
	RedisURL  string `yaml:"redis_url,omitempty"`
	KeyPrefix string `yaml:"key_prefix,omitempty"`
}

// ResolvedKeyPrefix returns the configured cache key prefix or "shelfd" by default.
func (c CacheConfig) ResolvedKeyPrefix() string {
	if p := strings.TrimRight(strings.TrimSpace(c.KeyPrefix), ":"); p != "" {
		return p
	}
	return "shelfd"
}

type AuthConfig struct {
	AdminUsername string `yaml:"admin_username"`
	AdminPassword string `yaml:"admin_password"`
}

type LoggingConfig struct {
	Level  string `yaml:"level"`  // "debug", "info", "warn", "error" (default "info")
	Format string `yaml:"format"` // "text", "json" (default "text")
}

type StaticCastDevice struct {
	ID       string `yaml:"id" json:"id"`
	Name     string `yaml:"name" json:"name"`
	Model    string `yaml:"model,omitempty" json:"model,omitempty"`
	Host     string `yaml:"host" json:"host"`
	Port     int    `yaml:"port,omitempty" json:"port,omitempty"`
	HasVideo bool   `yaml:"has_video,omitempty" json:"has_video,omitempty"`
}

type CastConfig struct {
	Enabled       bool               `yaml:"enabled"`
	LANBaseURL    string             `yaml:"lan_base_url,omitempty"`
	ReceiverAppID string             `yaml:"receiver_app_id,omitempty"`
	StaticDevices []StaticCastDevice `yaml:"static_devices,omitempty"`
}

// DefaultConfig returns the production/homelab default configuration.
func DefaultConfig() *Config {
	return &Config{
		Server: ServerConfig{
			Host:      "0.0.0.0",
			Port:      8080,
			JWTSecret: "",
			WebDir:    "/usr/share/shelfd/web",
		},
		Database: DatabaseConfig{
			Type: "sqlite",
			SQLite: SQLiteConfig{
				Path: "/data/sqlite.db",
			},
		},
		Storage: StorageConfig{
			LibraryDir:     "/library",
			DataDir:        "/data",
			MaxUploadBytes: DefaultMaxUploadBytes,
		},
		AI: AIConfig{
			Provider:            "ollama",
			BaseURL:             "http://host.docker.internal:11434",
			APIKey:              "",
			EmbeddingModel:      "nomic-embed-text",
			EmbeddingDimensions: 256,
			EmbeddingBatchSize:  50,
			TimeoutSeconds:      60,
			ChatModel:           "llama3.2:3b",
			SummaryModel:        "llama3.2:3b",
			Embedder: ModelEndpointConfig{
				Provider:       "ollama",
				BaseURL:        "http://host.docker.internal:11434",
				APIKey:         "",
				Model:          "nomic-embed-text",
				Dimensions:     256,
				BatchSize:      50,
				TimeoutSeconds: 60,
			},
			Chat: ModelEndpointConfig{
				Provider:       "ollama",
				BaseURL:        "http://host.docker.internal:11434",
				APIKey:         "",
				Model:          "llama3.2:3b",
				TimeoutSeconds: 60,
			},
			Transcription: TranscriptionConfig{
				Provider:       "auto",
				TimeoutSeconds: 600,
			},
		},
		MCP: MCPConfig{
			Enabled: true,
			Path:    "/mcp",
		},
		Plugins: PluginsConfig{
			Dir:                    "",
			IdleTimeoutSeconds:     120,
			CatalogCacheTTLSeconds: 900,
		},
		Cache: CacheConfig{
			RedisURL:  "",
			KeyPrefix: "shelfd",
		},
		Auth: AuthConfig{
			AdminUsername: "admin",
			AdminPassword: "",
		},
		Logging: LoggingConfig{
			Level:  "info",
			Format: "text",
		},
		Cast: CastConfig{
			Enabled: true,
		},
	}
}


// Load reads and parses a YAML configuration file with environment variable substitution.
func Load(path string) (*Config, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("reading config file %s: %w", path, err)
	}
	return Parse(data)
}

// Parse parses YAML configuration data with environment variable substitution and validation.
func Parse(data []byte) (*Config, error) {
	expanded := ExpandEnv(string(data))

	var raw struct {
		AI struct {
			Provider            *string `yaml:"provider"`
			BaseURL             *string `yaml:"base_url"`
			APIKey              *string `yaml:"api_key"`
			EmbeddingModel      *string `yaml:"embedding_model"`
			EmbeddingDimensions *int    `yaml:"embedding_dimensions"`
			EmbeddingBatchSize  *int    `yaml:"embedding_batch_size"`
			TimeoutSeconds      *int    `yaml:"timeout_seconds"`
			ChatModel           *string `yaml:"chat_model"`
			SummaryModel        *string `yaml:"summary_model"`
			Embedder            struct {
				Provider       *string `yaml:"provider"`
				BaseURL        *string `yaml:"base_url"`
				APIKey         *string `yaml:"api_key"`
				Model          *string `yaml:"model"`
				Dimensions     *int    `yaml:"dimensions"`
				BatchSize      *int    `yaml:"batch_size"`
				TimeoutSeconds *int    `yaml:"timeout_seconds"`
			} `yaml:"embedder"`
			Chat struct {
				Provider       *string `yaml:"provider"`
				BaseURL        *string `yaml:"base_url"`
				APIKey         *string `yaml:"api_key"`
				Model          *string `yaml:"model"`
				TimeoutSeconds *int    `yaml:"timeout_seconds"`
			} `yaml:"chat"`
			Transcription struct {
				Provider       *string `yaml:"provider"`
				BaseURL        *string `yaml:"base_url"`
				APIKey         *string `yaml:"api_key"`
				Model          *string `yaml:"model"`
				Language       *string `yaml:"language"`
				TimeoutSeconds *int    `yaml:"timeout_seconds"`
				BinaryPath     *string `yaml:"binary_path"`
				ModelsDir      *string `yaml:"models_dir"`
				Threads        *int    `yaml:"threads"`
				FFmpegPath     *string `yaml:"ffmpeg_path"`
			} `yaml:"transcription"`
		} `yaml:"ai"`
	}
	_ = yaml.Unmarshal([]byte(expanded), &raw)

	cfg := DefaultConfig()
	if err := yaml.Unmarshal([]byte(expanded), cfg); err != nil {
		return nil, fmt.Errorf("unmarshaling config yaml: %w", err)
	}

	if raw.AI.ChatModel != nil && raw.AI.SummaryModel == nil {
		cfg.AI.SummaryModel = *raw.AI.ChatModel
	} else if raw.AI.SummaryModel != nil && raw.AI.ChatModel == nil {
		cfg.AI.ChatModel = *raw.AI.SummaryModel
	} else if raw.AI.ChatModel != nil && raw.AI.SummaryModel != nil {
		cfg.AI.SummaryModel = *raw.AI.ChatModel
	}

	// Resolve Embedder inheritance from top-level AI
	if raw.AI.Embedder.Provider != nil {
		cfg.AI.Embedder.Provider = *raw.AI.Embedder.Provider
	} else if raw.AI.Provider != nil {
		cfg.AI.Embedder.Provider = *raw.AI.Provider
	}
	if raw.AI.Embedder.Model != nil {
		cfg.AI.Embedder.Model = *raw.AI.Embedder.Model
	} else if raw.AI.EmbeddingModel != nil {
		cfg.AI.Embedder.Model = *raw.AI.EmbeddingModel
	}
	if raw.AI.Embedder.Dimensions != nil {
		cfg.AI.Embedder.Dimensions = *raw.AI.Embedder.Dimensions
	} else if raw.AI.EmbeddingDimensions != nil {
		cfg.AI.Embedder.Dimensions = *raw.AI.EmbeddingDimensions
	}
	if raw.AI.Embedder.BatchSize != nil {
		cfg.AI.Embedder.BatchSize = *raw.AI.Embedder.BatchSize
	} else if raw.AI.EmbeddingBatchSize != nil {
		cfg.AI.Embedder.BatchSize = *raw.AI.EmbeddingBatchSize
	}
	if raw.AI.Embedder.TimeoutSeconds != nil {
		cfg.AI.Embedder.TimeoutSeconds = *raw.AI.Embedder.TimeoutSeconds
	} else if raw.AI.TimeoutSeconds != nil {
		cfg.AI.Embedder.TimeoutSeconds = *raw.AI.TimeoutSeconds
	}
	if raw.AI.Embedder.BaseURL != nil {
		cfg.AI.Embedder.BaseURL = *raw.AI.Embedder.BaseURL
	} else if raw.AI.BaseURL != nil && (raw.AI.Embedder.Provider == nil || *raw.AI.Embedder.Provider == cfg.AI.Provider) {
		cfg.AI.Embedder.BaseURL = *raw.AI.BaseURL
	} else if raw.AI.Embedder.Provider != nil && *raw.AI.Embedder.Provider != cfg.AI.Provider {
		cfg.AI.Embedder.BaseURL = DefaultBaseURLForProvider(cfg.AI.Embedder.Provider)
	}
	if raw.AI.Embedder.APIKey != nil {
		cfg.AI.Embedder.APIKey = *raw.AI.Embedder.APIKey
	} else if raw.AI.APIKey != nil && (raw.AI.Embedder.Provider == nil || *raw.AI.Embedder.Provider == cfg.AI.Provider) {
		cfg.AI.Embedder.APIKey = *raw.AI.APIKey
	} else if raw.AI.Embedder.Provider != nil && *raw.AI.Embedder.Provider != cfg.AI.Provider {
		cfg.AI.Embedder.APIKey = ""
	}

	// Resolve Chat inheritance from top-level AI
	if raw.AI.Chat.Provider != nil {
		cfg.AI.Chat.Provider = *raw.AI.Chat.Provider
	} else if raw.AI.Provider != nil {
		cfg.AI.Chat.Provider = *raw.AI.Provider
	}
	if raw.AI.Chat.Model != nil {
		cfg.AI.Chat.Model = *raw.AI.Chat.Model
	} else if raw.AI.ChatModel != nil {
		cfg.AI.Chat.Model = *raw.AI.ChatModel
	} else if raw.AI.SummaryModel != nil {
		cfg.AI.Chat.Model = *raw.AI.SummaryModel
	}
	if raw.AI.Chat.BaseURL != nil {
		cfg.AI.Chat.BaseURL = *raw.AI.Chat.BaseURL
	} else if raw.AI.BaseURL != nil && (raw.AI.Chat.Provider == nil || *raw.AI.Chat.Provider == cfg.AI.Provider) {
		cfg.AI.Chat.BaseURL = *raw.AI.BaseURL
	} else if raw.AI.Chat.Provider != nil && *raw.AI.Chat.Provider != cfg.AI.Provider {
		cfg.AI.Chat.BaseURL = DefaultBaseURLForProvider(cfg.AI.Chat.Provider)
	}
	if raw.AI.Chat.APIKey != nil {
		cfg.AI.Chat.APIKey = *raw.AI.Chat.APIKey
	} else if raw.AI.APIKey != nil && (raw.AI.Chat.Provider == nil || *raw.AI.Chat.Provider == cfg.AI.Provider) {
		cfg.AI.Chat.APIKey = *raw.AI.APIKey
	} else if raw.AI.Chat.Provider != nil && *raw.AI.Chat.Provider != cfg.AI.Provider {
		cfg.AI.Chat.APIKey = ""
	}
	if raw.AI.Chat.TimeoutSeconds != nil {
		cfg.AI.Chat.TimeoutSeconds = *raw.AI.Chat.TimeoutSeconds
	} else if raw.AI.TimeoutSeconds != nil {
		cfg.AI.Chat.TimeoutSeconds = *raw.AI.TimeoutSeconds
	}

	// Resolve Transcription configuration (explicit fields only unless provider is explicitly "openai")
	if raw.AI.Transcription.Provider != nil {
		cfg.AI.Transcription.Provider = NormalizeTranscriptionProvider(*raw.AI.Transcription.Provider)
	}
	transProvider := NormalizeTranscriptionProvider(cfg.AI.Transcription.Provider)
	if raw.AI.Transcription.BaseURL != nil {
		cfg.AI.Transcription.BaseURL = *raw.AI.Transcription.BaseURL
	} else if transProvider == "openai" {
		if strings.EqualFold(strings.TrimSpace(cfg.AI.Provider), "openai") && strings.TrimSpace(cfg.AI.BaseURL) != "" {
			cfg.AI.Transcription.BaseURL = cfg.AI.BaseURL
		} else {
			cfg.AI.Transcription.BaseURL = DefaultBaseURLForProvider("openai")
		}
	}
	if raw.AI.Transcription.APIKey != nil {
		cfg.AI.Transcription.APIKey = *raw.AI.Transcription.APIKey
	} else if transProvider == "openai" && strings.EqualFold(strings.TrimSpace(cfg.AI.Provider), "openai") && cfg.AI.APIKey != "" {
		cfg.AI.Transcription.APIKey = cfg.AI.APIKey
	}
	if raw.AI.Transcription.Model != nil {
		cfg.AI.Transcription.Model = *raw.AI.Transcription.Model
	}
	if raw.AI.Transcription.Language != nil {
		cfg.AI.Transcription.Language = *raw.AI.Transcription.Language
	}
	if raw.AI.Transcription.TimeoutSeconds != nil {
		cfg.AI.Transcription.TimeoutSeconds = *raw.AI.Transcription.TimeoutSeconds
	}
	if raw.AI.Transcription.BinaryPath != nil {
		cfg.AI.Transcription.BinaryPath = *raw.AI.Transcription.BinaryPath
	}
	if raw.AI.Transcription.ModelsDir != nil {
		cfg.AI.Transcription.ModelsDir = *raw.AI.Transcription.ModelsDir
	}
	if raw.AI.Transcription.Threads != nil {
		cfg.AI.Transcription.Threads = *raw.AI.Transcription.Threads
	}
	if raw.AI.Transcription.FFmpegPath != nil {
		cfg.AI.Transcription.FFmpegPath = *raw.AI.Transcription.FFmpegPath
	}

	if err := cfg.Validate(); err != nil {
		return nil, fmt.Errorf("validating config: %w", err)
	}

	return cfg, nil
}

var envPattern = regexp.MustCompile(`\$\{([a-zA-Z_][a-zA-Z0-9_]*)(?::-([^}]*))?\}|\$([a-zA-Z_][a-zA-Z0-9_]*)`)

// ExpandEnv substitutes environment variables in the format ${VAR}, ${VAR:-default}, or $VAR.
func ExpandEnv(s string) string {
	return envPattern.ReplaceAllStringFunc(s, func(m string) string {
		matches := envPattern.FindStringSubmatch(m)
		if len(matches) > 1 && matches[1] != "" {
			val, exists := os.LookupEnv(matches[1])
			if exists && val != "" {
				return val
			}
			if len(matches) > 2 && matches[2] != "" {
				return matches[2]
			}
			return ""
		}
		if len(matches) > 3 && matches[3] != "" {
			return os.Getenv(matches[3])
		}
		return m
	})
}

// ValidateSSRF verifies that a URL does not target link-local or cloud metadata IP addresses.
func ValidateSSRF(rawURL string) error {
	if strings.TrimSpace(rawURL) == "" {
		return nil
	}
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return fmt.Errorf("invalid URL: %w", err)
	}
	hostname := parsed.Hostname()
	if hostname == "" {
		return nil
	}

	lowerHost := strings.ToLower(hostname)
	if lowerHost == "169.254.169.254" || strings.HasPrefix(lowerHost, "169.254.") {
		return fmt.Errorf("prohibited cloud metadata address: %s", hostname)
	}
	if lowerHost == "metadata.google.internal" || lowerHost == "metadata" {
		return fmt.Errorf("prohibited cloud metadata host: %s", hostname)
	}

	if ip := net.ParseIP(hostname); ip != nil {
		if ip4 := ip.To4(); ip4 != nil {
			if ip4[0] == 169 && ip4[1] == 254 {
				return fmt.Errorf("prohibited IPv4 link-local address: %s", hostname)
			}
		} else {
			if ip.IsLinkLocalUnicast() || ip.IsLinkLocalMulticast() {
				return fmt.Errorf("prohibited IPv6 link-local address: %s", hostname)
			}
			if strings.EqualFold(ip.String(), "fd00:ec2::254") {
				return fmt.Errorf("prohibited IPv6 cloud metadata address: %s", hostname)
			}
		}
	}

	return nil
}

// Validate checks configuration invariants.
func (c *Config) Validate() error {
	if c.Server.Port < 1 || c.Server.Port > 65535 {
		return fmt.Errorf("server.port must be between 1 and 65535, got %d", c.Server.Port)
	}
	if strings.TrimSpace(c.Server.Host) == "" {
		c.Server.Host = "0.0.0.0"
	}

	dbType := strings.ToLower(strings.TrimSpace(c.Database.Type))
	if dbType != "sqlite" && dbType != "postgres" {
		return fmt.Errorf("database.type must be 'sqlite' or 'postgres', got '%s'", c.Database.Type)
	}
	c.Database.Type = dbType

	if c.Database.Type == "sqlite" && strings.TrimSpace(c.Database.SQLite.Path) == "" {
		return fmt.Errorf("database.sqlite.path is required when database.type is sqlite")
	}
	if c.Database.Type == "postgres" && strings.TrimSpace(c.Database.Postgres.DSN) == "" {
		return fmt.Errorf("database.postgres.dsn is required when database.type is postgres")
	}

	if strings.TrimSpace(c.Storage.LibraryDir) == "" {
		return fmt.Errorf("storage.library_dir must not be empty")
	}
	if strings.TrimSpace(c.Storage.DataDir) == "" {
		return fmt.Errorf("storage.data_dir must not be empty")
	}
	if c.Storage.MaxUploadBytes <= 0 {
		c.Storage.MaxUploadBytes = DefaultMaxUploadBytes
	}

	if c.AI.Provider != "" {
		provider := strings.ToLower(strings.TrimSpace(c.AI.Provider))
		if provider != "ollama" && provider != "openai" && provider != "google" && provider != "gemini" {
			return fmt.Errorf("ai.provider must be 'ollama', 'openai', or 'google', got '%s'", c.AI.Provider)
		}
		c.AI.Provider = provider
	}
	if c.AI.Embedder.Provider != "" {
		provider := strings.ToLower(strings.TrimSpace(c.AI.Embedder.Provider))
		if provider != "ollama" && provider != "openai" && provider != "google" && provider != "gemini" {
			return fmt.Errorf("ai.embedder.provider must be 'ollama', 'openai', or 'google', got '%s'", c.AI.Embedder.Provider)
		}
		c.AI.Embedder.Provider = provider
	} else if c.AI.Provider != "" {
		c.AI.Embedder.Provider = c.AI.Provider
	}
	if c.AI.Chat.Provider != "" {
		provider := strings.ToLower(strings.TrimSpace(c.AI.Chat.Provider))
		if provider != "ollama" && provider != "openai" && provider != "google" && provider != "gemini" {
			return fmt.Errorf("ai.chat.provider must be 'ollama', 'openai', or 'google', got '%s'", c.AI.Chat.Provider)
		}
		c.AI.Chat.Provider = provider
	} else if c.AI.Provider != "" {
		c.AI.Chat.Provider = c.AI.Provider
	}

	transProvider := NormalizeTranscriptionProvider(c.AI.Transcription.Provider)
	switch transProvider {
	case "auto", "openai", "whisper_cpp":
		c.AI.Transcription.Provider = transProvider
	default:
		return fmt.Errorf("ai.transcription.provider must be 'auto', 'openai', or 'whisper_cpp', got '%s'", c.AI.Transcription.Provider)
	}

	if c.AI.ChatModel == "" && c.AI.SummaryModel != "" {
		c.AI.ChatModel = c.AI.SummaryModel
	} else if c.AI.SummaryModel == "" && c.AI.ChatModel != "" {
		c.AI.SummaryModel = c.AI.ChatModel
	}

	// Bidirectional dimension synchronization
	if c.AI.Embedder.Dimensions > 0 {
		c.AI.EmbeddingDimensions = c.AI.Embedder.Dimensions
	} else if c.AI.EmbeddingDimensions > 0 {
		c.AI.Embedder.Dimensions = c.AI.EmbeddingDimensions
	} else {
		c.AI.EmbeddingDimensions = 256
		c.AI.Embedder.Dimensions = 256
	}

	// Bidirectional batch size synchronization
	if c.AI.Embedder.BatchSize > 0 {
		c.AI.EmbeddingBatchSize = c.AI.Embedder.BatchSize
	} else if c.AI.EmbeddingBatchSize > 0 {
		c.AI.Embedder.BatchSize = c.AI.EmbeddingBatchSize
	} else {
		c.AI.EmbeddingBatchSize = 50
		c.AI.Embedder.BatchSize = 50
	}

	// Timeout synchronization (defaults to 60 seconds; transcription defaults to 600 seconds)
	if c.AI.TimeoutSeconds <= 0 {
		c.AI.TimeoutSeconds = 60
	}
	if c.AI.Embedder.TimeoutSeconds <= 0 {
		c.AI.Embedder.TimeoutSeconds = c.AI.TimeoutSeconds
	}
	if c.AI.Chat.TimeoutSeconds <= 0 {
		c.AI.Chat.TimeoutSeconds = c.AI.TimeoutSeconds
	}
	if c.AI.Transcription.TimeoutSeconds <= 0 {
		c.AI.Transcription.TimeoutSeconds = 600
	}

	// SSRF guards across all configured endpoints
	if err := ValidateSSRF(c.AI.BaseURL); err != nil {
		return fmt.Errorf("ai.base_url contains %w", err)
	}
	if err := ValidateSSRF(c.AI.Embedder.BaseURL); err != nil {
		return fmt.Errorf("ai.embedder.base_url contains %w", err)
	}
	if err := ValidateSSRF(c.AI.Chat.BaseURL); err != nil {
		return fmt.Errorf("ai.chat.base_url contains %w", err)
	}
	if err := ValidateSSRF(c.AI.Transcription.BaseURL); err != nil {
		return fmt.Errorf("ai.transcription.base_url contains %w", err)
	}

	if c.Logging.Level == "" {
		c.Logging.Level = "info"
	}
	switch strings.ToLower(strings.TrimSpace(c.Logging.Level)) {
	case "debug", "info", "warn", "warning", "error":
		c.Logging.Level = strings.ToLower(strings.TrimSpace(c.Logging.Level))
		if c.Logging.Level == "warning" {
			c.Logging.Level = "warn"
		}
	default:
		return fmt.Errorf("logging.level must be 'debug', 'info', 'warn', or 'error', got '%s'", c.Logging.Level)
	}

	if c.Logging.Format == "" {
		c.Logging.Format = "text"
	}
	switch strings.ToLower(strings.TrimSpace(c.Logging.Format)) {
	case "text", "json":
		c.Logging.Format = strings.ToLower(strings.TrimSpace(c.Logging.Format))
	default:
		return fmt.Errorf("logging.format must be 'text' or 'json', got '%s'", c.Logging.Format)
	}

	return nil
}

// parseTimeoutSeconds parses an integer number of seconds (e.g. "120") or a duration string (e.g. "2m", "120s").
func parseTimeoutSeconds(v string) (int, bool) {
	v = strings.TrimSpace(v)
	if v == "" {
		return 0, false
	}
	if secs, err := strconv.Atoi(v); err == nil && secs > 0 {
		return secs, true
	}
	if d, err := time.ParseDuration(v); err == nil && d > 0 {
		secs := int(d.Seconds())
		if secs > 0 {
			return secs, true
		}
	}
	return 0, false
}

// ApplyEnvOverrides overrides configuration values from standard SHELFD_* environment variables.
func ApplyEnvOverrides(cfg *Config) {
	if v := os.Getenv("SHELFD_SERVER_HOST"); v != "" {
		cfg.Server.Host = v
	}
	if v := os.Getenv("SHELFD_SERVER_PORT"); v != "" {
		if p, err := strconv.Atoi(v); err == nil {
			cfg.Server.Port = p
		}
	} else if v := os.Getenv("PORT"); v != "" {
		if p, err := strconv.Atoi(v); err == nil {
			cfg.Server.Port = p
		}
	}
	if v := os.Getenv("SHELFD_JWT_SECRET"); v != "" {
		cfg.Server.JWTSecret = v
	} else if v := os.Getenv("SHELFD_SERVER_JWT_SECRET"); v != "" {
		cfg.Server.JWTSecret = v
	} else if v := os.Getenv("JWT_SECRET"); v != "" {
		cfg.Server.JWTSecret = v
	}
	if v := os.Getenv("SHELFD_SERVER_WEB_DIR"); v != "" {
		cfg.Server.WebDir = v
	} else if v := os.Getenv("SHELFD_WEB_DIR"); v != "" {
		cfg.Server.WebDir = v
	}

	if v := os.Getenv("SHELFD_DATABASE_TYPE"); v != "" {
		cfg.Database.Type = strings.ToLower(strings.TrimSpace(v))
	}
	if v := os.Getenv("SHELFD_SQLITE_PATH"); v != "" {
		cfg.Database.SQLite.Path = v
	}
	if v := os.Getenv("SHELFD_DATABASE_POSTGRES_DSN"); v != "" {
		cfg.Database.Postgres.DSN = v
	} else if v := os.Getenv("SHELFD_POSTGRES_DSN"); v != "" {
		cfg.Database.Postgres.DSN = v
	}

	if v := os.Getenv("SHELFD_STORAGE_LIBRARY_DIR"); v != "" {
		cfg.Storage.LibraryDir = v
	} else if v := os.Getenv("SHELFD_LIBRARY_DIR"); v != "" {
		cfg.Storage.LibraryDir = v
	}
	if v := os.Getenv("SHELFD_STORAGE_DATA_DIR"); v != "" {
		cfg.Storage.DataDir = v
	} else if v := os.Getenv("SHELFD_DATA_DIR"); v != "" {
		cfg.Storage.DataDir = v
	}
	if v := strings.TrimSpace(os.Getenv("SHELFD_STORAGE_MAX_UPLOAD_BYTES")); v != "" {
		if n, err := strconv.ParseInt(v, 10, 64); err == nil && n > 0 {
			cfg.Storage.MaxUploadBytes = n
		}
	}

	// Legacy AI environment overrides
	if v := os.Getenv("SHELFD_AI_PROVIDER"); v != "" {
		cfg.AI.Provider = strings.ToLower(strings.TrimSpace(v))
		cfg.AI.Embedder.Provider = cfg.AI.Provider
		cfg.AI.Chat.Provider = cfg.AI.Provider
	}
	if v := os.Getenv("SHELFD_AI_BASE_URL"); v != "" {
		cfg.AI.BaseURL = v
		cfg.AI.Embedder.BaseURL = v
		cfg.AI.Chat.BaseURL = v
	}
	if v := os.Getenv("SHELFD_AI_API_KEY"); v != "" {
		cfg.AI.APIKey = v
		cfg.AI.Embedder.APIKey = v
		cfg.AI.Chat.APIKey = v
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDING_MODEL"); v != "" {
		cfg.AI.EmbeddingModel = v
		cfg.AI.Embedder.Model = v
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDING_DIMENSIONS"); v != "" {
		if dims, err := strconv.Atoi(v); err == nil && dims > 0 {
			cfg.AI.EmbeddingDimensions = dims
			cfg.AI.Embedder.Dimensions = dims
		}
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDING_BATCH_SIZE"); v != "" {
		if bs, err := strconv.Atoi(v); err == nil && bs > 0 {
			cfg.AI.EmbeddingBatchSize = bs
			cfg.AI.Embedder.BatchSize = bs
		}
	} else if v := os.Getenv("SHELFD_AI_BATCH_SIZE"); v != "" {
		if bs, err := strconv.Atoi(v); err == nil && bs > 0 {
			cfg.AI.EmbeddingBatchSize = bs
			cfg.AI.Embedder.BatchSize = bs
		}
	}
	if v := os.Getenv("SHELFD_AI_TIMEOUT_SECONDS"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.TimeoutSeconds = secs
			cfg.AI.Embedder.TimeoutSeconds = secs
			cfg.AI.Chat.TimeoutSeconds = secs
		}
	} else if v := os.Getenv("SHELFD_AI_TIMEOUT"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.TimeoutSeconds = secs
			cfg.AI.Embedder.TimeoutSeconds = secs
			cfg.AI.Chat.TimeoutSeconds = secs
		}
	}
	if v := os.Getenv("SHELFD_AI_CHAT_MODEL"); v != "" {
		cfg.AI.ChatModel = v
		cfg.AI.Chat.Model = v
		if cfg.AI.SummaryModel == "" {
			cfg.AI.SummaryModel = v
		}
	}
	if v := os.Getenv("SHELFD_AI_SUMMARY_MODEL"); v != "" {
		cfg.AI.SummaryModel = v
		if cfg.AI.Chat.Model == "" || cfg.AI.ChatModel == "" {
			cfg.AI.ChatModel = v
			cfg.AI.Chat.Model = v
		}
	}

	// Specific Embedder environment overrides
	if v := os.Getenv("SHELFD_AI_EMBEDDER_PROVIDER"); v != "" {
		cfg.AI.Embedder.Provider = strings.ToLower(strings.TrimSpace(v))
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_BASE_URL"); v != "" {
		cfg.AI.Embedder.BaseURL = v
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_API_KEY"); v != "" {
		cfg.AI.Embedder.APIKey = v
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_MODEL"); v != "" {
		cfg.AI.Embedder.Model = v
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_DIMENSIONS"); v != "" {
		if dims, err := strconv.Atoi(v); err == nil && dims > 0 {
			cfg.AI.Embedder.Dimensions = dims
			cfg.AI.EmbeddingDimensions = dims
		}
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_BATCH_SIZE"); v != "" {
		if bs, err := strconv.Atoi(v); err == nil && bs > 0 {
			cfg.AI.Embedder.BatchSize = bs
			cfg.AI.EmbeddingBatchSize = bs
		}
	}
	if v := os.Getenv("SHELFD_AI_EMBEDDER_TIMEOUT_SECONDS"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Embedder.TimeoutSeconds = secs
		}
	} else if v := os.Getenv("SHELFD_AI_EMBEDDER_TIMEOUT"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Embedder.TimeoutSeconds = secs
		}
	}

	// Specific Chat environment overrides
	if v := os.Getenv("SHELFD_AI_CHAT_PROVIDER"); v != "" {
		cfg.AI.Chat.Provider = strings.ToLower(strings.TrimSpace(v))
	}
	if v := os.Getenv("SHELFD_AI_CHAT_BASE_URL"); v != "" {
		cfg.AI.Chat.BaseURL = v
	}
	if v := os.Getenv("SHELFD_AI_CHAT_API_KEY"); v != "" {
		cfg.AI.Chat.APIKey = v
	}
	if v := os.Getenv("SHELFD_AI_CHAT_MODEL"); v != "" {
		cfg.AI.Chat.Model = v
	}
	if v := os.Getenv("SHELFD_AI_CHAT_TIMEOUT_SECONDS"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Chat.TimeoutSeconds = secs
		}
	} else if v := os.Getenv("SHELFD_AI_CHAT_TIMEOUT"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Chat.TimeoutSeconds = secs
		}
	}

	// Specific Transcription environment overrides
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_PROVIDER"); v != "" {
		cfg.AI.Transcription.Provider = NormalizeTranscriptionProvider(v)
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_BASE_URL"); v != "" {
		cfg.AI.Transcription.BaseURL = v
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_API_KEY"); v != "" {
		cfg.AI.Transcription.APIKey = v
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_MODEL"); v != "" {
		cfg.AI.Transcription.Model = v
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_LANGUAGE"); v != "" {
		cfg.AI.Transcription.Language = strings.TrimSpace(v)
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_TIMEOUT_SECONDS"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Transcription.TimeoutSeconds = secs
		}
	} else if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_TIMEOUT"); v != "" {
		if secs, ok := parseTimeoutSeconds(v); ok {
			cfg.AI.Transcription.TimeoutSeconds = secs
		}
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_BINARY_PATH"); v != "" {
		cfg.AI.Transcription.BinaryPath = strings.TrimSpace(v)
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_MODELS_DIR"); v != "" {
		cfg.AI.Transcription.ModelsDir = strings.TrimSpace(v)
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_THREADS"); v != "" {
		if th, err := strconv.Atoi(strings.TrimSpace(v)); err == nil && th > 0 {
			cfg.AI.Transcription.Threads = th
		}
	}
	if v := os.Getenv("SHELFD_AI_TRANSCRIPTION_FFMPEG_PATH"); v != "" {
		cfg.AI.Transcription.FFmpegPath = strings.TrimSpace(v)
	}

	// Resync dimensions and batch size
	if cfg.AI.Embedder.Dimensions > 0 {
		cfg.AI.EmbeddingDimensions = cfg.AI.Embedder.Dimensions
	} else if cfg.AI.EmbeddingDimensions > 0 {
		cfg.AI.Embedder.Dimensions = cfg.AI.EmbeddingDimensions
	}
	if cfg.AI.Embedder.BatchSize > 0 {
		cfg.AI.EmbeddingBatchSize = cfg.AI.Embedder.BatchSize
	} else if cfg.AI.EmbeddingBatchSize > 0 {
		cfg.AI.Embedder.BatchSize = cfg.AI.EmbeddingBatchSize
	}

	if v := os.Getenv("SHELFD_MCP_ENABLED"); v != "" {
		if b, err := strconv.ParseBool(v); err == nil {
			cfg.MCP.Enabled = b
		}
	}
	if v := os.Getenv("SHELFD_MCP_PATH"); v != "" {
		cfg.MCP.Path = v
	}

	if v := os.Getenv("SHELFD_PLUGINS_DIR"); v != "" {
		cfg.Plugins.Dir = strings.TrimSpace(v)
	}
	if v := os.Getenv("SHELFD_PLUGINS_IDLE_TIMEOUT_SECONDS"); v != "" {
		if secs, err := strconv.Atoi(strings.TrimSpace(v)); err == nil && secs > 0 {
			cfg.Plugins.IdleTimeoutSeconds = secs
		}
	}
	if v := os.Getenv("SHELFD_PLUGINS_CATALOG_CACHE_TTL_SECONDS"); v != "" {
		if secs, err := strconv.Atoi(strings.TrimSpace(v)); err == nil {
			cfg.Plugins.CatalogCacheTTLSeconds = secs
		}
	}
	if v := os.Getenv("SHELFD_REDIS_URL"); v != "" {
		cfg.Cache.RedisURL = strings.TrimSpace(v)
	} else if v := os.Getenv("SHELFD_CACHE_REDIS_URL"); v != "" {
		cfg.Cache.RedisURL = strings.TrimSpace(v)
	}
	if v := os.Getenv("SHELFD_CACHE_KEY_PREFIX"); v != "" {
		cfg.Cache.KeyPrefix = strings.TrimSpace(v)
	}

	if v := os.Getenv("SHELFD_ADMIN_USERNAME"); v != "" {

		cfg.Auth.AdminUsername = v
	} else if v := os.Getenv("SHELFD_AUTH_ADMIN_USERNAME"); v != "" {
		cfg.Auth.AdminUsername = v
	}
	if v := os.Getenv("SHELFD_ADMIN_PASSWORD"); v != "" {
		cfg.Auth.AdminPassword = v
	} else if v := os.Getenv("SHELFD_AUTH_ADMIN_PASSWORD"); v != "" {
		cfg.Auth.AdminPassword = v
	}

	if v := os.Getenv("SHELFD_LOG_LEVEL"); v != "" {
		cfg.Logging.Level = strings.ToLower(strings.TrimSpace(v))
	} else if v := os.Getenv("LOG_LEVEL"); v != "" {
		cfg.Logging.Level = strings.ToLower(strings.TrimSpace(v))
	}
	if v := os.Getenv("SHELFD_LOG_FORMAT"); v != "" {
		cfg.Logging.Format = strings.ToLower(strings.TrimSpace(v))
	} else if v := os.Getenv("LOG_FORMAT"); v != "" {
		cfg.Logging.Format = strings.ToLower(strings.TrimSpace(v))
	}

	if v := os.Getenv("SHELFD_CAST_ENABLED"); v != "" {
		if b, err := strconv.ParseBool(strings.TrimSpace(v)); err == nil {
			cfg.Cast.Enabled = b
		}
	}
	if v := os.Getenv("SHELFD_CAST_LAN_BASE_URL"); v != "" {
		cfg.Cast.LANBaseURL = strings.TrimRight(strings.TrimSpace(v), "/")
	}
	if v, ok := os.LookupEnv("SHELFD_CAST_RECEIVER_APP_ID"); ok {
		cfg.Cast.ReceiverAppID = strings.TrimSpace(v)
	}
	if v, ok := os.LookupEnv("SHELFD_CAST_STATIC_DEVICES"); ok {
		cfg.Cast.StaticDevices = parseStaticCastDevicesEnv(v)
	}
}

// parseStaticCastDevicesEnv parses comma-separated entries formatted as
// "id|name|host:port|video|model" (only host or host:port is required).
func parseStaticCastDevicesEnv(raw string) []StaticCastDevice {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil
	}
	parts := strings.Split(trimmed, ",")
	devices := make([]StaticCastDevice, 0, len(parts))
	for i, part := range parts {
		entry := strings.TrimSpace(part)
		if entry == "" {
			continue
		}
		fields := strings.Split(entry, "|")
		var dev StaticCastDevice
		switch len(fields) {
		case 1:
			dev.Host, dev.Port = splitHostPortDefault(fields[0], 8009)
			dev.ID = fmt.Sprintf("static-%d", i+1)
			dev.Name = dev.Host
		case 2:
			dev.Name = strings.TrimSpace(fields[0])
			dev.Host, dev.Port = splitHostPortDefault(fields[1], 8009)
			dev.ID = fmt.Sprintf("static-%d", i+1)
		default:
			dev.ID = strings.TrimSpace(fields[0])
			dev.Name = strings.TrimSpace(fields[1])
			dev.Host, dev.Port = splitHostPortDefault(fields[2], 8009)
			if len(fields) >= 4 {
				v := strings.ToLower(strings.TrimSpace(fields[3]))
				dev.HasVideo = v == "true" || v == "1" || v == "video" || v == "tv"
			}
			if len(fields) >= 5 {
				dev.Model = strings.TrimSpace(fields[4])
			}
		}
		if dev.Host == "" {
			continue
		}
		if dev.ID == "" {
			dev.ID = fmt.Sprintf("%s:%d", dev.Host, dev.Port)
		}
		if dev.Name == "" {
			dev.Name = dev.ID
		}
		devices = append(devices, dev)
	}
	return devices
}

func splitHostPortDefault(raw string, defaultPort int) (string, int) {
	s := strings.TrimSpace(raw)
	if h, pStr, err := net.SplitHostPort(s); err == nil {
		if p, pErr := strconv.Atoi(pStr); pErr == nil && p > 0 {
			return h, p
		}
		return h, defaultPort
	}
	return s, defaultPort
}

// ResolveConfigPath locates the active configuration file in order of priority:
// 1. Explicit CLI flag argument
// 2. SHELFD_CONFIG environment variable
// 3. Candidate files: config.yaml, /config/config.yaml, /data/config.yaml, /config.yaml
func ResolveConfigPath(explicit string) string {
	if strings.TrimSpace(explicit) != "" {
		return explicit
	}
	if envPath := os.Getenv("SHELFD_CONFIG"); strings.TrimSpace(envPath) != "" {
		return envPath
	}
	candidates := []string{
		"config.yaml",
		"/config/config.yaml",
		"/data/config.yaml",
		"/config.yaml",
	}
	for _, c := range candidates {
		if _, err := os.Stat(c); err == nil {
			return c
		}
	}
	return ""
}

