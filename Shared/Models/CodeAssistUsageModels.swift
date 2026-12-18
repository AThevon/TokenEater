import Foundation

// MARK: - retrieveUserQuota

/// `POST https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuota`:
/// what Gemini CLI's `/stats` shows, one bucket per model (and per token
/// type), each with the share left today and when it resets.
struct CodeAssistQuotaResponse: Decodable, Sendable {
    let buckets: [Bucket]

    enum CodingKeys: String, CodingKey {
        case buckets
    }

    init(buckets: [Bucket]) {
        self.buckets = buckets
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        buckets = container.decodeLossyArray(Bucket.self, forKey: .buckets)
    }

    struct Bucket: Decodable, Sendable {
        /// Decoded for the canary only: what is left, as a count the
        /// screens do not show (the share says the same, on every plan).
        let remainingAmount: String?
        let remainingFraction: Double?
        let resetTime: Date?
        let tokenType: String?
        let modelId: String?

        enum CodingKeys: String, CodingKey {
            case remainingAmount, remainingFraction, resetTime, tokenType, modelId
        }

        init(remainingAmount: String? = nil, remainingFraction: Double?, resetTime: Date?, tokenType: String? = nil, modelId: String?) {
            self.remainingAmount = remainingAmount
            self.remainingFraction = remainingFraction
            self.resetTime = resetTime
            self.tokenType = tokenType
            self.modelId = modelId
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            remainingAmount = try? container.decodeIfPresent(String.self, forKey: .remainingAmount)
            remainingFraction = GeminiDecoding.number(container, .remainingFraction)
            resetTime = GeminiDecoding.date(container, .resetTime)
            tokenType = try? container.decodeIfPresent(String.self, forKey: .tokenType)
            modelId = try? container.decodeIfPresent(String.self, forKey: .modelId)
        }
    }

    /// One daily window per model (`model:gemini-2.5-pro/daily`), the most
    /// limited bucket when a model has several (requests and tokens). A
    /// bucket with no model or no known share is left out rather than drawn
    /// as 0%.
    func payload(plan: String?) -> ProviderPayload {
        var order: [String] = []
        var tightest: [String: Bucket] = [:]
        for bucket in buckets {
            guard let model = bucket.modelId?.trimmingCharacters(in: .whitespaces), !model.isEmpty,
                  !model.contains(where: \.isWhitespace), let fraction = bucket.remainingFraction else { continue }
            if let known = tightest[model], let knownFraction = known.remainingFraction, knownFraction <= fraction { continue }
            if tightest[model] == nil { order.append(model) }
            tightest[model] = bucket
        }
        let windows = order.compactMap { model -> ProviderWindow? in
            guard let bucket = tightest[model], let fraction = bucket.remainingFraction else { return nil }
            let used = (1 - min(max(fraction, 0), 1)) * 100
            return ProviderWindow(
                id: ProviderWindow.modelScopedID(model: model, window: WindowCadence.daily.rawValue),
                title: Self.modelName(model),
                usedPercent: used,
                resetsAt: bucket.resetTime,
                duration: 86_400,
                isIdle: used == 0
            )
        }
        return ProviderPayload(windows: windows, planLabel: plan)
    }

    /// `gemini-2.5-pro` reads "Gemini 2.5 Pro".
    static func modelName(_ model: String) -> String {
        let last = model.split(separator: "/").last.map(String.init) ?? model
        return last.split(separator: "-").map { word in
            let text = String(word)
            guard let first = text.first, first.isLetter else { return text }
            return first.uppercased() + text.dropFirst()
        }.joined(separator: " ")
    }
}
