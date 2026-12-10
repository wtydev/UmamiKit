import Foundation

/// Shared event names so every app reports an identical funnel.
///
/// Add app-specific events with `track("feature_used", ...)` and the same
/// snake_case style; the names below cover the common onboarding, paywall and
/// purchase funnel.
public enum UmamiEventName: String, Sendable, CaseIterable {
    case onboardingStarted = "onboarding_started"
    case onboardingStepCompleted = "onboarding_step_completed"
    case onboardingCompleted = "onboarding_completed"

    case paywallViewed = "paywall_viewed"
    case paywallPlanSelected = "paywall_plan_selected"
    case paywallPurchaseTapped = "paywall_purchase_tapped"
    case paywallDismissed = "paywall_dismissed"

    case trialStarted = "trial_started"
    case purchaseCompleted = "purchase_completed"
    case purchaseCancelled = "purchase_cancelled"
    case purchaseFailed = "purchase_failed"
    case restoreCompleted = "restore_completed"

    case featureUsed = "feature_used"
}

public extension UmamiClient {
    /// Typed convenience for the standard funnel.
    @discardableResult
    func track(
        _ event: UmamiEventName,
        url: String,
        title: String? = nil,
        properties: [String: UmamiValue] = [:]
    ) -> Bool {
        track(event.rawValue, url: url, title: title, properties: properties)
    }

    /// The standard paywall funnel in one call.
    ///
    /// ```swift
    /// UmamiClient.shared.trackPaywallStep(
    ///     .purchaseCompleted,
    ///     properties: ["plan": "yearly", "product": "pro.yearly"]
    /// )
    /// ```
    @discardableResult
    func trackPaywallStep(
        _ event: UmamiEventName,
        properties: [String: UmamiValue] = [:]
    ) -> Bool {
        track(event, url: "/paywall", title: "Paywall", properties: properties)
    }
}
