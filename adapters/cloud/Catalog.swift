import Foundation

// Optional, public metadata queries. Never pass a bearer token or a reply.
enum Catalog {
    struct Model: Codable {
        let id: String
        var voices: [String] = []
        var formats: [String] = []
        var providers: [String] = []
    }

    static func decode(_ data: Data, provider: Provider) throws -> [Model] {
        guard data.count <= 16 * 1024 * 1024 else { throw CloudError("Model catalog too large.") }
        let object = try JSONSerialization.jsonObject(with: data)
        if provider == .hf, let rows = object as? [[String: Any]] {
            return rows.compactMap { row in
                guard let id = row["id"] as? String,
                    let routes = row["inferenceProviderMapping"] as? [[String: Any]]
                else { return nil }
                let live = routes.filter {
                    $0["task"] as? String == "text-to-speech" && $0["status"] as? String == "live"
                }
                guard !live.isEmpty else { return nil }
                return Model(id: id, providers: live.compactMap { $0["provider"] as? String })
            }
        }
        if provider == .openrouter, let rows = (object as? [String: Any])?["data"] as? [[String: Any]] {
            return rows.compactMap { row in
                guard let id = row["id"] as? String,
                    let outputs = row["output_modalities"] as? [[String: Any]],
                    let speech = outputs.first(where: { $0["type"] as? String == "speech" }),
                    let parameters = speech["supported_parameters"] as? [String: Any]
                else { return nil }
                func values(_ name: String) -> [String] {
                    (parameters[name] as? [String: Any])?["values"] as? [String] ?? []
                }
                return Model(id: id, voices: values("voice"), formats: values("response_format"))
            }
        }
        throw CloudError("Unexpected model catalog.")
    }

    static func list(_ provider: Provider) async throws -> [Model] {
        let address: String
        switch provider {
        case .openai:
            return provider.defaultModels.map { Model(id: $0, voices: provider.defaultVoices, formats: ["pcm"]) }
        case .hf:
            address =
                "https://huggingface.co/api/models?pipeline_tag=text-to-speech&inference_provider=all&limit=500&expand=inferenceProviderMapping"
        case .openrouter:
            address = "https://openrouter.ai/api/v1/audio/speech/models"
        }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let (data, response) = try await session.data(from: URL(string: address)!)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw CloudError("Cannot read public model catalog.")
        }
        return try decode(data, provider: provider)
    }
}
