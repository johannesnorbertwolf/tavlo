// fmcli: one-shot wrapper around Apple's on-device foundation model (FoundationModels).
// stdin: JSON {"system": "...", "prompt": "...", "max_tokens": 800, "temperature": 0.3}
// stdout: JSON {"text": "...", "error": null, "seconds": 1.2}
import Foundation
import FoundationModels

struct Req: Decodable { let system: String; let prompt: String; let max_tokens: Int?; let temperature: Double? }
struct Resp: Encodable { let text: String?; let error: String?; let seconds: Double }

@main
struct FMCLI {
    static func main() async {
        let data = FileHandle.standardInput.readDataToEndOfFile()
        let t0 = Date()
        func emit(_ r: Resp) {
            let enc = JSONEncoder()
            if let d = try? enc.encode(r) { FileHandle.standardOutput.write(d) }
        }
        guard let req = try? JSONDecoder().decode(Req.self, from: data) else {
            emit(Resp(text: nil, error: "bad request json", seconds: 0)); return
        }
        let model = SystemLanguageModel.default
        guard case .available = model.availability else {
            emit(Resp(text: nil, error: "model unavailable: \(model.availability)", seconds: 0)); return
        }
        let session = LanguageModelSession(model: model, instructions: req.system)
        var opts = GenerationOptions(temperature: req.temperature ?? 0.3,
                                     maximumResponseTokens: req.max_tokens ?? 800)
        _ = opts
        do {
            let r = try await session.respond(to: req.prompt, options: opts)
            emit(Resp(text: r.content, error: nil, seconds: Date().timeIntervalSince(t0)))
        } catch {
            emit(Resp(text: nil, error: "\(error)", seconds: Date().timeIntervalSince(t0)))
        }
        opts = GenerationOptions()
    }
}
