import Foundation

struct APIClient {
    enum ClientError: LocalizedError {
        case invalidEndpoint
        case invalidResponse
        case server(String)

        var errorDescription: String? {
            switch self {
            case .invalidEndpoint:
                "The ScreenSage server address is invalid."
            case .invalidResponse:
                "The ScreenSage server returned an unreadable response."
            case let .server(message):
                message
            }
        }
    }

    private struct AskRequest: Encodable {
        let question: String
        let image: String
        let detail: String?
        let focus: ScreenPoint
    }

    private struct ErrorResponse: Decodable {
        let error: String
    }

    let endpoint: URL

    init(endpoint: URL? = URL(string: "http://127.0.0.1:3000/api/ask")) throws {
        guard let endpoint else { throw ClientError.invalidEndpoint }
        self.endpoint = endpoint
    }

    func ask(
        question: String,
        jpeg: Data,
        detailJPEG: Data? = nil,
        focus: ScreenPoint
    ) async throws -> Guidance {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.timeoutInterval = 190
        request.httpBody = try JSONEncoder().encode(AskRequest(
            question: question,
            image: "data:image/jpeg;base64,\(jpeg.base64EncodedString())",
            detail: detailJPEG.map { "data:image/jpeg;base64,\($0.base64EncodedString())" },
            focus: focus
        ))

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data).error)
                ?? "ScreenSage could not answer right now."
            throw ClientError.server(message)
        }
        do {
            return try JSONDecoder().decode(Guidance.self, from: data)
        } catch {
            throw ClientError.invalidResponse
        }
    }
}
