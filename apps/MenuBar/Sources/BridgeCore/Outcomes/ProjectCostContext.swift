import Foundation

/// A cited figure from a separately prepared local study. It is not a Hub
/// accounting/1 charge, and records do not add up to a project bill.
public struct ProjectCostContext: Codable, Equatable, Sendable {
    public enum Basis: String, Codable, Sendable {
        case reportedCost = "reported-cost"
        case allocatedEstimate = "allocated-estimate"
        case apiEquivalentEstimate = "api-equivalent-estimate"
        case forecast

        public var label: String {
            switch self {
            case .reportedCost: return "Reported cost"
            case .allocatedEstimate: return "Estimated allocation"
            case .apiEquivalentEstimate: return "Estimated API equivalent"
            case .forecast: return "Forecast, not incurred"
            }
        }
    }

    public var title: String
    /// Description of the observed cohort, never a claim about every session.
    public var scope: String
    public var period: String
    /// A validated decimal string retained from the source; the UI never sums.
    public var amount: String
    public var currency: String
    public var basis: Basis
    public var caveat: String
    public var observedAt: String
    public var source: ProjectProfile.Source

    public var isWellFormed: Bool {
        let expression = #"^(0|[1-9][0-9]{0,11})(\.[0-9]{1,4})?$"#
        return !title.isEmpty && title.count <= 160 && !scope.isEmpty && scope.count <= 300 &&
            !period.isEmpty && period.count <= 200 && !caveat.isEmpty && caveat.count <= 500 &&
            amount.range(of: expression, options: .regularExpression) != nil &&
            currency.range(of: #"^[A-Z]{3}$"#, options: .regularExpression) != nil &&
            source.path.hasPrefix("/")
    }
}
