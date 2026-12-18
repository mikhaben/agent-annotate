import Foundation
import Security
import VikyEngineAppleCloudSTT
import VikyRustRecognition

struct ProviderModel: Equatable {
    let id: String
    let name: String
    var price: String?

    var label: String { price.map { "\(name) · \($0)" } ?? name }
}

enum Provider: String, CaseIterable, Codable {
    case groq, openai, elevenlabs, mistral, fireworks, xai, openrouter

    var name: String {
        switch self {
        case .groq: "Groq"
        case .openai: "OpenAI"
        case .elevenlabs: "ElevenLabs"
        case .mistral: "Mistral"
        case .fireworks: "Fireworks"
        case .xai: "xAI"
        case .openrouter: "OpenRouter"
        }
    }

    var account: String { "\(rawValue)-api-key" }

    var writesText: Bool { !textModels.isEmpty }

    var keyPrefixes: [String] {
        switch self {
        case .groq: ["gsk_"]
        case .openai: ["sk-proj-", "sk-"]
        case .elevenlabs: ["sk_"]
        case .mistral: []
        case .fireworks: ["fw_"]
        case .xai: ["xai-"]
        case .openrouter: ["sk-or-v1-"]
        }
    }

    func mask(_ key: String) -> String {
        let prefix = keyPrefixes.first { key.hasPrefix($0) && key.count > $0.count + 8 } ?? ""
        return prefix + String(repeating: "•", count: 12) + String(key.suffix(4))
    }

    var voiceModels: [ProviderModel] {
        switch self {
        case .groq: [ProviderModel(id: "whisper-large-v3-turbo", name: "Whisper Large v3 Turbo", price: "$0.04/hr"),
                     ProviderModel(id: "whisper-large-v3", name: "Whisper Large v3", price: "$0.111/hr")]
        case .openai: [ProviderModel(id: "gpt-transcribe", name: "GPT Transcribe", price: "$0.27/hr")]
        case .elevenlabs: [ProviderModel(id: "scribe_v2", name: "Scribe v2", price: "$0.20/hr"),
                           ProviderModel(id: "scribe_v3", name: "Scribe v3", price: "$0.20/hr")]
        case .mistral: [ProviderModel(id: "voxtral-mini-latest", name: "Voxtral Mini", price: "$0.18/hr")]
        case .fireworks: [ProviderModel(id: "whisper-v3-turbo", name: "Whisper v3 Turbo", price: "$0.054/hr"),
                          ProviderModel(id: "whisper-v3", name: "Whisper v3", price: "$0.09/hr")]
        case .xai: [ProviderModel(id: "grok-stt", name: "Grok STT", price: "$0.10/audio-hr")]
        case .openrouter: [ProviderModel(id: "deepgram/nova-3", name: "Deepgram Nova-3"),
                           ProviderModel(id: "openai/whisper-large-v3-turbo", name: "Whisper Large v3 Turbo"),
                           ProviderModel(id: "nvidia/parakeet-tdt-0.6b-v3", name: "Parakeet TDT v3"),
                           ProviderModel(id: "google/chirp-3", name: "Google Chirp 3"),
                           ProviderModel(id: "openai/gpt-transcribe", name: "GPT Transcribe"),
                           ProviderModel(id: "elevenlabs/scribe-v2", name: "Scribe v2"),
                           ProviderModel(id: "cohere/transcribe-2", name: "Cohere Transcribe 2"),
                           ProviderModel(id: "qwen/qwen-audio-3.1-asr-flash", name: "Qwen Audio 3.1 ASR Flash")]
        }
    }

    var textModels: [ProviderModel] {
        switch self {
        case .groq: [ProviderModel(id: "openai/gpt-oss-120b", name: "GPT-OSS 120B"),
                     ProviderModel(id: "openai/gpt-oss-20b", name: "GPT-OSS 20B"),
                     ProviderModel(id: "qwen/qwen3.8-27b", name: "Qwen3.8 27B")]
        case .openai: [ProviderModel(id: "gpt-6.2-sol", name: "GPT-6.2 Sol"),
                       ProviderModel(id: "gpt-6.1-terra", name: "GPT-6.1 Terra"),
                       ProviderModel(id: "gpt-6-luna", name: "GPT-6 Luna")]
        case .mistral: [ProviderModel(id: "mistral-large-latest", name: "Mistral Large"),
                        ProviderModel(id: "mistral-small-latest", name: "Mistral Small")]
        case .openrouter: [ProviderModel(id: "anthropic/claude-sonnet-5.5", name: "Claude Sonnet 5.5"),
                           ProviderModel(id: "google/gemini-3.8-flash", name: "Gemini 3.8 Flash"),
                           ProviderModel(id: "openai/gpt-6.2-sol", name: "GPT-6.2 Sol")]
        case .elevenlabs, .fireworks, .xai: []
        }
    }

    private var descriptor: STTWireDescriptor? {
        switch self {
        case .groq: .groq
        case .openai: .openAI
        case .mistral: .mistral
        case .fireworks: .fireworks
        case .openrouter: .openRouter
        case .elevenlabs, .xai: nil
        }
    }

    var endpoint: URL? { descriptor?.baseURL }

    func transcriber(model: String, apiKey: String, send: RustCloudSTTEngine.Send? = nil) -> RustCloudSTTEngine {
        let route: RustCloudSTTEngine.Route = switch self {
        case .elevenlabs: .elevenLabs(model: model)
        case .xai: .xai
        default:
            if let descriptor, let endpoint { .openAICompatible(descriptor, baseURL: endpoint, model: model) }
            else { preconditionFailure("OpenAI-compatible providers carry a wire descriptor") }
        }
        guard let send else { return RustCloudSTTEngine(route: route, apiKey: apiKey, compress: false) }
        return RustCloudSTTEngine(route: route, apiKey: apiKey, compress: false, send: send)
    }

    func verify(_ key: String) async -> KeyCheck {
        let verdict = switch self {
        case .elevenlabs: await ElevenLabsSTTEngine(apiKey: key).verifyAPIKey()
        case .xai: await XAISTTEngine(apiKey: key).verifyAPIKey()
        default: await openAICompatibleVerifier(key).verifyAPIKey()
        }
        switch verdict {
        case .valid: return .valid
        case let .invalid(reason): return .refused(reason)
        case let .unreachable(reason): return .unreachable(reason)
        }
    }

    private func openAICompatibleVerifier(_ key: String) -> OpenAICompatibleSTTEngine {
        guard let descriptor, let endpoint, let model = voiceModels.first?.id else {
            preconditionFailure("OpenAI-compatible providers carry a wire descriptor and models")
        }
        return OpenAICompatibleSTTEngine(baseURL: endpoint, apiKey: key, model: model, descriptor: descriptor)
    }
}

struct VoiceChoice: Equatable {
    var provider: Provider
    var model: String

    static let standard = VoiceChoice(provider: .openai, model: "gpt-transcribe")
}

enum KeyCheck: Equatable {
    case valid
    case refused(String)
    case unreachable(String)
}

protocol KeyStore {
    func read(_ provider: Provider) throws -> String?
    func save(_ key: String, for provider: Provider) throws
    func remove(_ provider: Provider) throws
}

struct KeychainIssue: LocalizedError {
    let status: OSStatus
    let provider: Provider

    var errorDescription: String? {
        let reason = SecCopyErrorMessageString(status, nil) as String? ?? "status \(status)"
        return "The Keychain refused the \(provider.name) key: \(reason)"
    }
}

struct KeychainKeyStore: KeyStore {
    private func query(_ provider: Provider) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.mikeben.agent-annotate", kSecAttrAccount: provider.account]
    }

    func read(_ provider: Provider) throws -> String? {
        var lookup = query(provider)
        lookup[kSecReturnData] = true
        lookup[kSecMatchLimit] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data else { throw KeychainIssue(status: status, provider: provider) }
        return String(data: data, encoding: .utf8)
    }

    func save(_ key: String, for provider: Provider) throws {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query(provider) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw KeychainIssue(status: update, provider: provider) }
        var item = query(provider)
        item[kSecValueData] = data
        item[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlocked
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainIssue(status: status, provider: provider) }
    }

    func remove(_ provider: Provider) throws {
        let status = SecItemDelete(query(provider) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainIssue(status: status, provider: provider)
        }
    }
}
