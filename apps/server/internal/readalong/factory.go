package readalong

import (
	"fmt"
	"strings"

	"github.com/shelfd/shelfd/internal/config"
)

// ResolveTranscriber selects the active transcription backend using ai.transcription settings:
//   - Explicit "openai": creates OpenAITranscriber (requires api_key or custom base_url).
//   - Explicit "whisper_cpp": creates WhisperCPPTranscriber (requires local whisper-cli binary).
//   - "auto" (default):
//     1. explicit ai.transcription.base_url -> openai
//     2. local whisper-cli binary found -> whisper_cpp
//     3. explicit ai.transcription.api_key or top-level OpenAI api_key -> openai
//     4. clear error describing how to configure transcription.
func ResolveTranscriber(cfg config.AIConfig, dataDir string) (Transcriber, string, error) {
	tc := cfg.Transcription
	provider := config.NormalizeTranscriptionProvider(tc.Provider)

	fallbackOpenAIKey := ""
	if strings.EqualFold(strings.TrimSpace(cfg.Provider), "openai") || strings.EqualFold(strings.TrimSpace(cfg.Chat.Provider), "openai") {
		if strings.TrimSpace(cfg.APIKey) != "" {
			fallbackOpenAIKey = strings.TrimSpace(cfg.APIKey)
		} else if strings.TrimSpace(cfg.Chat.APIKey) != "" {
			fallbackOpenAIKey = strings.TrimSpace(cfg.Chat.APIKey)
		}
	}

	effectiveOpenAIKey := strings.TrimSpace(tc.APIKey)
	if effectiveOpenAIKey == "" && provider == "openai" {
		effectiveOpenAIKey = fallbackOpenAIKey
	}

	switch provider {
	case "openai":
		if effectiveOpenAIKey == "" && strings.TrimSpace(tc.BaseURL) == "" {
			return nil, "", fmt.Errorf("openai transcription requires ai.transcription.api_key (or ai.api_key when ai.provider is openai) or a custom ai.transcription.base_url")
		}
		tr := NewOpenAITranscriber(tc, fallbackOpenAIKey)
		return tr, tr.Name(), nil

	case "whisper_cpp":
		tr, err := NewWhisperCPPTranscriber(tc, dataDir)
		if err != nil {
			return nil, "", err
		}
		return tr, tr.Name(), nil

	case "auto":
		if strings.TrimSpace(tc.BaseURL) != "" {
			tr := NewOpenAITranscriber(tc, fallbackOpenAIKey)
			return tr, tr.Name(), nil
		}
		if _, err := ResolveWhisperCPPBinary(tc.BinaryPath); err == nil {
			tr, wErr := NewWhisperCPPTranscriber(tc, dataDir)
			if wErr != nil {
				return nil, "", wErr
			}
			return tr, tr.Name(), nil
		}
		if strings.TrimSpace(tc.APIKey) != "" || fallbackOpenAIKey != "" {
			tr := NewOpenAITranscriber(tc, fallbackOpenAIKey)
			return tr, tr.Name(), nil
		}
		return nil, "", fmt.Errorf("no transcription provider available: neither whisper-cli is installed locally nor an OpenAI transcription api_key/base_url is configured")

	default:
		return nil, "", fmt.Errorf("unsupported ai.transcription.provider %q", tc.Provider)
	}
}
