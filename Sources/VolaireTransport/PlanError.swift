import Foundation

/// A failed `PlanClient` call. Descriptions are fixed text: they never contain server messages,
/// credentials or user content. Task cancellation is reported as `CancellationError` instead.
public enum PlanError: LocalizedError, Equatable, Sendable {
    /// Identifiers the server sent about a rejected request, filtered to short identifier characters.
    public struct Rejection: Equatable, Sendable {
        /// `nil` when the failure arrived inside an open stream.
        public let status: Int?
        public let code: String?
        public let param: String?
        public let requestID: String?
    }

    case invalidArgument
    case rejected(Rejection)
    /// The model stopped early. `reason` is e.g. `max_output_tokens`.
    case incomplete(reason: String?, requestID: String?)
    /// The stream ended or broke before `response.completed`.
    case interrupted
    case refused
    case emptyOutput
    case invalidResponse
    case tooLarge
    case timedOut
    case network

    /// The service did not accept the sign-in or key.
    public static let unauthorized = PlanError.rejected(.init(status: 401, code: nil, param: nil, requestID: nil))

    public var errorDescription: String? {
        switch self {
        case .invalidArgument: "The token, model or input is empty, malformed or too large."
        case .rejected(let rejection): Self.describe(rejection)
        case .incomplete: "The model stopped before finishing its response."
        case .interrupted: "The response was interrupted before it completed."
        case .refused: "The model declined this request."
        case .emptyOutput: "The model returned no text."
        case .invalidResponse: "The model service returned a response Volaire could not read."
        case .tooLarge: "The response exceeded Volaire's size limit."
        case .timedOut: "The request to the model service timed out."
        case .network: "Volaire could not reach the model service."
        }
    }

    private static func describe(_ rejection: Rejection) -> String {
        switch rejection.code {
        case "subscription_sharing_usage_limit_exceeded":
            return "Your ChatGPT plan's usage limit or the limit set for this app was reached. "
                + "Check https://chatgpt.com/settings/usage."
        case "subscription_sharing_usage_unavailable":
            return "ChatGPT plan usage could not be checked. Try again later."
        case "subscription_sharing_user_unavailable":
            return "Your ChatGPT account information is temporarily unavailable. Try again later."
        case "subscription_sharing_user_not_eligible":
            return "ChatGPT plan usage is not available for this account or workspace."
        case "subscription_sharing_unsupported_capability":
            return "This model or request is not supported with ChatGPT plan usage."
        case "subscription_sharing_route_not_supported":
            return "ChatGPT plan usage does not permit this operation."
        case "subscription_sharing_invalid_user":
            return "Your ChatGPT sign-in could not be validated."
        case "chatpass_v2_scope_not_authorized", "chatpass_v2_invalid_authorization_context":
            return "Volaire has not been granted permission to use your ChatGPT plan this way."
        default: break
        }
        switch rejection.status {
        case 402: return "The provider reports that your balance or limit is used up."
        case 401: return "The model service did not accept your sign-in or API key. Check it under Account."
        case 403: return "The model service did not permit this request for your account or region."
        case 429: return "The model service is limiting requests. Try again later."
        case 500, 502, 503, 504: return "The model service is temporarily unavailable. Try again later."
        case let status?: return "The model service rejected the request (HTTP \(status))."
        case nil: return "The model service reported that the response failed."
        }
    }
}
