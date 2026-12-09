import Foundation

/// The full static catalogue of AI providers, in the app's canonical display order:
/// on-device Apple Intelligence, the three free-cloud providers, the three CLI tools,
/// the six local runners, the paid cloud providers, then `custom` last.
public enum ProviderCatalog {
    public static let all: [ProviderSpec] = [
        ProviderSpec(
            id: "apple", name: "Apple Intelligence", logo: "apple",
            transport: .appleFoundation, tier: .onDevice,
            detect: .appleIntelligence, needsAPIKey: false
        ),
        ProviderSpec(
            id: "gemini", name: "Gemini", logo: "gemini",
            transport: .openAIChat, tier: .freeCloud,
            defaultBaseURL: "https://generativelanguage.googleapis.com/v1beta/openai",
            // Both on the free tier. 2.5 Flash is deprecated and has been served by 3.5
            // Flash-Lite since 1 Dec 2026; 2.5 Flash-Lite is closed to new users.
            defaultModel: "gemini-4-hydrogen",
            defaultFastModel: "gemini-3.5-flash-lite",
            models: ["gemini-4-hydrogen", "gemini-3.8-flash", "gemini-3.5-flash-lite"],
            apiKeyURL: "https://aistudio.google.com/apikey"
        ),
        ProviderSpec(
            id: "groq", name: "Groq", logo: "groq",
            transport: .openAIChat, tier: .freeCloud,
            defaultBaseURL: "https://api.groq.com/openai/v1",
            // llama-3.1-8b-instant was shut down on the free and developer tiers on 16 Aug 2026.
            defaultModel: "openai/gpt-oss-120b",
            defaultFastModel: "openai/gpt-oss-20b",
            models: ["openai/gpt-oss-120b", "openai/gpt-oss-20b"],
            apiKeyURL: "https://console.groq.com/keys"
        ),
        ProviderSpec(
            id: "openrouter", name: "OpenRouter", logo: "openrouter",
            transport: .openAIChat, tier: .freeCloud,
            defaultBaseURL: "https://openrouter.ai/api/v1",
            // The free gpt-oss endpoints are gone. Free models come and go here faster than
            // anywhere else, so the smart one is also the fast one, and `openrouter/free` — the
            // router over whatever is free today — is one click away.
            defaultModel: "nvidia/nemotron-3.5-super-vl:free",
            models: ["nvidia/nemotron-3.5-super-vl:free", "openrouter/free"],
            apiKeyURL: "https://openrouter.ai/keys"
        ),
        ProviderSpec(
            id: "claude-cli", name: "Claude Code", logo: "claude-cli",
            transport: .claudeCLI, tier: .cli,
            // Claude Code's own aliases, which it resolves to the newest model of each line.
            defaultModel: "sonnet", defaultFastModel: "haiku",
            models: ["opus", "sonnet", "haiku"],
            detect: .executable("claude"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "codex-cli", name: "Codex CLI", logo: "codex-cli",
            transport: .codexCLI, tier: .cli,
            detect: .executable("codex"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "gemini-cli", name: "Gemini CLI", logo: "gemini-cli",
            transport: .geminiCLI, tier: .cli,
            detect: .executable("gemini"), needsAPIKey: false,
            supportsJSONSchema: false
        ),
        ProviderSpec(
            id: "ollama", name: "Ollama", logo: "ollama",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://127.0.0.1:11434/v1",
            // Small enough for an 8 GB Mac. Whatever is pulled can be typed instead.
            defaultModel: "llama3.2",
            models: ["gemma4", "qwen3.8", "llama3.2"],
            detect: .http("http://127.0.0.1:11434/api/tags"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "lmstudio", name: "LM Studio", logo: "lmstudio",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://localhost:1234/v1",
            detect: .http("http://localhost:1234/v1/models"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "llamacpp", name: "llama.cpp", logo: "llamacpp",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://127.0.0.1:8080/v1",
            detect: .http("http://127.0.0.1:8080/health"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "mlx", name: "MLX", logo: "mlx",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://127.0.0.1:8080/v1",
            detect: .executable("mlx_lm.server"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "jan", name: "Jan", logo: "jan",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://127.0.0.1:1337/v1",
            detect: .appBundle("Jan.app"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "gpt4all", name: "GPT4All", logo: "gpt4all",
            transport: .openAIChat, tier: .local,
            defaultBaseURL: "http://localhost:4891/v1",
            detect: .appBundle("gpt4all.app"), needsAPIKey: false
        ),
        ProviderSpec(
            id: "openai", name: "OpenAI", logo: "openai",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.openai.com/v1",
            // gpt-4.1-nano was shut down on 23 Oct 2026 and gpt-4.1-mini shuts down on 14 Jan
            // 2027, with gpt-6-luna as OpenAI's named replacement. Both new models reason, and
            // refuse `temperature: 0` — which the provider drops on the 400 that says so.
            defaultModel: "gpt-6.2-sol",
            defaultFastModel: "gpt-6-luna",
            models: ["gpt-6.2-sol", "gpt-6.1-terra", "gpt-6-luna"],
            apiKeyURL: "https://platform.openai.com/api-keys"
        ),
        ProviderSpec(
            id: "anthropic", name: "Anthropic", logo: "anthropic",
            transport: .anthropic, tier: .paidCloud,
            defaultBaseURL: "https://api.anthropic.com",
            defaultModel: "claude-sonnet-5-5",
            defaultFastModel: "claude-haiku-5-5",
            models: ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"],
            apiKeyURL: "https://console.anthropic.com/settings/keys"
        ),
        ProviderSpec(
            id: "perplexity", name: "Perplexity", logo: "perplexity",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.perplexity.ai",
            // Sonar on Chat Completions is served through the Agent API since 27 Sep 2026; the
            // same requests keep working.
            defaultModel: "sonar-pro",
            defaultFastModel: "sonar",
            models: ["sonar-pro", "sonar"],
            apiKeyURL: "https://www.perplexity.ai/settings/api"
        ),
        ProviderSpec(
            id: "xai", name: "xAI", logo: "xai",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.x.ai/v1",
            // grok-3-mini is no longer listed.
            defaultModel: "grok-4.7",
            defaultFastModel: "grok-4.3",
            models: ["grok-4.7", "grok-4.3"],
            apiKeyURL: "https://console.x.ai"
        ),
        ProviderSpec(
            id: "mistral", name: "Mistral", logo: "mistral",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.mistral.ai/v1",
            // Large 4 always reasons and answers in content chunks, which the provider reads.
            defaultModel: "mistral-large-latest",
            defaultFastModel: "mistral-small-latest",
            models: ["mistral-large-latest", "mistral-small-latest"],
            apiKeyURL: "https://console.mistral.ai/api-keys"
        ),
        ProviderSpec(
            id: "deepseek", name: "DeepSeek", logo: "deepseek",
            transport: .openAIChat, tier: .paidCloud,
            // deepseek-chat was discontinued on 24 Jul 2026. DeepSeek takes `json_object` but not
            // `json_schema`, which the provider falls back to on the 400.
            defaultBaseURL: "https://api.deepseek.com",
            defaultModel: "deepseek-v4-pro",
            defaultFastModel: "deepseek-flash",
            models: ["deepseek-v4-pro", "deepseek-flash"],
            apiKeyURL: "https://platform.deepseek.com/api_keys"
        ),
        ProviderSpec(
            id: "cohere", name: "Cohere", logo: "cohere",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.cohere.ai/compatibility/v1",
            defaultModel: "command-a-plus-05-2026",
            defaultFastModel: "command-r7b-12-2024",
            models: ["command-a-plus-05-2026", "command-a-03-2025", "command-r7b-12-2024"],
            apiKeyURL: "https://dashboard.cohere.com/api-keys"
        ),
        ProviderSpec(
            id: "fireworks", name: "Fireworks AI", logo: "fireworks",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.fireworks.ai/inference/v1",
            // Llama 3.1 8B is no longer served serverless.
            defaultModel: "accounts/fireworks/models/deepseek-v4p1-flash-1017",
            defaultFastModel: "accounts/fireworks/models/glm-5p3-flash",
            models: ["accounts/fireworks/models/deepseek-v4p1-flash-1017", "accounts/fireworks/models/glm-5p3-flash"],
            apiKeyURL: "https://fireworks.ai/account/api-keys"
        ),
        ProviderSpec(
            id: "together", name: "Together AI", logo: "together",
            transport: .openAIChat, tier: .paidCloud,
            // Llama 3.3 70B Turbo left serverless on 22 Oct 2026; api.together.ai is the
            // documented host now.
            defaultBaseURL: "https://api.together.ai/v1",
            defaultModel: "deepseek-ai/DeepSeek-V4.1-Flash-1017",
            defaultFastModel: "zai-org/GLM-5.3-Flash",
            models: ["deepseek-ai/DeepSeek-V4.1-Flash-1017", "zai-org/GLM-5.3-Flash"],
            apiKeyURL: "https://api.together.xyz/settings/api-keys"
        ),
        ProviderSpec(
            id: "cloudflare", name: "Cloudflare Workers AI", logo: "cloudflare",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.cloudflare.com/client/v4/accounts/{account}/ai/v1",
            // @cf/meta/llama-3.1-8b-instruct was deprecated on 30 May 2026.
            defaultModel: "@cf/deepseek-ai/deepseek-v4.1-flash-1017",
            defaultFastModel: "@cf/google/gemma-4-26b-a4b-it",
            models: ["@cf/deepseek-ai/deepseek-v4.1-flash-1017", "@cf/google/gemma-4-26b-a4b-it", "@cf/openai/gpt-oss-20b"],
            apiKeyURL: "https://dash.cloudflare.com/profile/api-tokens"
        ),
        ProviderSpec(
            id: "huggingface", name: "Hugging Face", logo: "huggingface",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://router.huggingface.co/v1",
            defaultModel: "deepseek-ai/DeepSeek-V4.1-Flash-1017",
            defaultFastModel: "zai-org/GLM-5.3-Flash",
            models: ["deepseek-ai/DeepSeek-V4.1-Flash-1017", "zai-org/GLM-5.3-Flash"],
            apiKeyURL: "https://huggingface.co/settings/tokens"
        ),
        ProviderSpec(
            id: "sambanova", name: "SambaNova", logo: "sambanova",
            transport: .openAIChat, tier: .paidCloud,
            defaultBaseURL: "https://api.sambanova.ai/v1",
            // Meta-Llama-3.1-8B-Instruct was removed on 14 Apr 2026. Every SambaCloud model is
            // labelled Preview, so there is no production pick to make.
            defaultModel: "GLM-5.3",
            defaultFastModel: "MiniMax-M3.1-Flash",
            models: ["GLM-5.3", "MiniMax-M3.1-Flash"],
            apiKeyURL: "https://cloud.sambanova.ai/apis"
        ),
        ProviderSpec(
            id: "custom", name: "Custom", logo: "custom",
            transport: .openAIChat, tier: .custom,
            needsAPIKey: false
        ),
    ]

    public static func spec(_ id: String) -> ProviderSpec? {
        all.first { $0.id == id }
    }

    /// Values an earlier build wrote as a provider's default — a model or a base URL — that
    /// this build no longer uses for it, most of them because the provider has shut them down.
    ///
    /// Earlier builds saved the default base URL into every provider's config, and stored values
    /// outrank the catalogue, so a catalogue that moves on would never reach anyone who had
    /// already picked the provider. `ProviderConfig.droppingRetiredDefaults` clears exactly
    /// these values, and nothing that was never a default.
    public static let retiredDefaults: [String: Set<String>] = [
        "gemini": ["gemini-2.5-flash", "gemini-2.5-flash-lite"],
        "groq": ["llama-3.1-8b-instant"],
        "openrouter": ["openai/gpt-oss-120b:free", "openai/gpt-oss-20b:free"],
        "openai": ["gpt-4.1-mini", "gpt-4.1-nano"],
        "anthropic": ["claude-sonnet-5", "claude-haiku-4-5", "claude-haiku-4-5-20251001"],
        "xai": ["grok-3-mini"],
        "deepseek": ["deepseek-chat", "https://api.deepseek.com/v1"],
        "fireworks": ["accounts/fireworks/models/llama-v3p1-8b-instruct"],
        "together": ["meta-llama/Llama-3.3-70B-Instruct-Turbo", "https://api.together.xyz/v1"],
        "cloudflare": ["@cf/meta/llama-3.1-8b-instruct"],
        "huggingface": ["meta-llama/Llama-3.1-8B-Instruct"],
        "sambanova": ["Meta-Llama-3.1-8B-Instruct"],
    ]
}
