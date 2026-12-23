import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXHuggingFace
import Tokenizers
import WhisperKit

enum InterpreterError: LocalizedError {
    case length, empty, model, silence
    var errorDescription: String? {
        switch self {
        case .length: "Metin uzun. İki parçaya bölüp tekrar dene."
        case .empty: "Çeviri alınamadı."
        case .model: "Model listesi okunamadı."
        case .silence: "Konuşma algılanmadı."
        }
    }
}
enum Models {
    static func files(at root: URL, manifest: Data) throws -> [ModelFile] {
        try Asset.list(manifest).map { asset in
            guard let url = URL(string: asset.src) else { throw InterpreterError.model }
            return ModelFile(url: url, destination: root.appendingPathComponent(asset.path),
                size: asset.bytes, sha256: asset.digest, group: asset.pack == "hy" ? "Hy-MT3" : "Large v3 Turbo")
        }
    }

    static func translation(at root: URL) async throws -> ModelContainer {
        #if os(iOS)
        MLX.Memory.cacheLimit = 96 * 1024 * 1024
        #endif
        return try await LLMModelFactory.shared.loadContainer(from: root.appendingPathComponent("HyMT3"), using: #huggingFaceTokenizerLoader())
    }

    // The first load compiles the model for the Neural Engine; prewarm keeps memory low while that happens.
    static func whisper(at root: URL, first: Bool) async throws -> WhisperKit {
        let folder = root.appendingPathComponent("models/argmaxinc/whisperkit-coreml/openai_whisper-large-v3-v20240930_626MB")
        let tokenizer = root.appendingPathComponent("models/openai/whisper-large-v3")
        #if os(macOS)
        let compute = ModelComputeOptions(melCompute:.cpuOnly, audioEncoderCompute:.cpuOnly, textDecoderCompute:.cpuOnly)
        #else
        let compute = ModelComputeOptions()
        #endif
        return try await WhisperKit(WhisperKitConfig(modelFolder: folder.path, tokenizerFolder: tokenizer,
            computeOptions:compute, verbose:false, prewarm:first, load:true, download:false))
    }

    static func recognize(_ audio: [Float], kit: WhisperKit, pair: Pair, auto: Bool) async throws -> (String, Pair) {
        func decode(_ automatic: Bool) async throws -> [TranscriptionResult] {
            let options = DecodingOptions(task:.transcribe, language:automatic ? nil : pair.from.rawValue,
                temperatureFallbackCount:1, detectLanguage:automatic, skipSpecialTokens:true, withoutTimestamps:true)
            return try await kit.transcribe(audioArray:audio, decodeOptions:options)
        }
        var output = try await decode(auto)
        try Task.checkCancellation()
        let detected = output.first?.language
        if auto && detected != pair.from.rawValue && detected != pair.to.rawValue {
            output = try await decode(false)
        }
        let direction = auto ? pair.oriented(detected) : pair
        let text = output.map(\.text).joined(separator:" ").trimmingCharacters(in:.whitespacesAndNewlines)
        guard !text.isEmpty else { throw InterpreterError.silence }
        return (normalize(text, direction.from), direction)
    }

    static func normalize(_ text:String, _ language:Lang) -> String {
        language == .zh ? text.applyingTransform(StringTransform("Traditional-Simplified"), reverse:false) ?? text : text
    }

    static func convert(_ text:String, pair:Pair, model:ModelContainer,
                        update: @escaping @Sendable (String) async -> Void) async throws -> String {
        let prompt = pair.prompt(text)
        for temperature: Float in [0.7, 0] {
            try Task.checkCancellation()
            let session = ChatSession(model, generateParameters:.init(maxTokens:temperature == 0 ? 768 : min(640, max(128, text.count * 3)),
                temperature:temperature, topP:0.6, topK:20, repetitionPenalty:1.05))
            var output = ""
            var limited = false
            var last = 0.0
            for try await piece in session.streamDetails(to:prompt) {
                try Task.checkCancellation()
                switch piece {
                case .chunk(let part):
                    output += part
                    let now = ProcessInfo.processInfo.systemUptime
                    if now - last >= 0.12 {
                        await update(output)
                        last = now
                    }
                case .info(let info):
                    if case .length = info.stopReason { limited = true }
                default: break
                }
            }
            let answer = output.trimmingCharacters(in:.whitespacesAndNewlines)
            if !limited && !answer.isEmpty { return normalize(answer, pair.to) }
            await update("")
            if limited && temperature == 0 { throw InterpreterError.length }
        }
        throw InterpreterError.empty
    }
}
