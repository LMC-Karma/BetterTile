import Foundation
import Testing
@testable import BetterTileCore

private let safari = "com.apple.Safari"
private let figma = "com.figma.Desktop"
private let notes = "com.apple.Notes"

@Test func rulesCapabilitiesMatchTheirNames() {
    #expect(ApplicationRule.manageNormally.allowsDirectPlacement)
    #expect(ApplicationRule.manageNormally.allowsBentoParticipation)

    #expect(ApplicationRule.excludeFromBento.allowsDirectPlacement,
            "a shortcut aimed at it still works")
    #expect(!ApplicationRule.excludeFromBento.allowsBentoParticipation)

    #expect(!ApplicationRule.ignoreEverywhere.allowsDirectPlacement)
    #expect(!ApplicationRule.ignoreEverywhere.allowsBentoParticipation)
}

// MARK: - Deterministic migration and storage

/// Repeated identifiers use the last entry in either source order.
@Test func aRepeatedIdentifierUsesTheLastEntry() throws {
    let rules: [ApplicationRule] = [.excludeFromBento, .ignoreEverywhere]
    for order in [rules, Array(rules.reversed())] {
        let json = try JSONSerialization.data(withJSONObject: order.map {
            ["bundleIdentifier": safari, "rule": $0.rawValue]
        })
        let decoded = try JSONDecoder().decode(ApplicationRuleSet.self, from: json)
        #expect(decoded.rule(for: safari) == order.last)
        #expect(decoded.entries.count == 1)
    }
}

// MARK: - Enabled switch

@Test func aDisabledRuleIsKeptButTheAppIsManagedNormally() {
    var rules = ApplicationRuleSet()
    rules.set(.ignoreEverywhere, for: safari)
    rules.setEnabled(false, for: safari)
    #expect(rules.rule(for: safari) == .manageNormally)
    #expect(rules.configuredRule(for: safari) == .ignoreEverywhere)
    #expect(!rules.isEnabled(for: safari))
    #expect(rules.ruledBundleIdentifiers == [safari])
    #expect(!rules.isEmpty)
    rules.setEnabled(true, for: safari)
    #expect(rules.rule(for: safari) == .ignoreEverywhere)
}

@Test func changingTheParticipationKeepsTheEnabledState() {
    var rules = ApplicationRuleSet()
    rules.set(.ignoreEverywhere, for: safari)
    rules.setEnabled(false, for: safari)
    rules.set(.excludeFromBento, for: safari)
    #expect(rules.configuredRule(for: safari) == .excludeFromBento)
    #expect(!rules.isEnabled(for: safari))
    // Manage Normally still removes the rule, disabled or not.
    rules.set(.manageNormally, for: safari)
    #expect(rules.isEmpty)
    #expect(rules.configuredRule(for: safari) == nil)
}

@Test func rulesSavedBeforeTheEnabledSwitchLoadEnabled() throws {
    let json = Data("""
    [{"bundleIdentifier":"com.apple.Safari","rule":"ignoreEverywhere"},{"bundleIdentifier":"com.figma.Desktop","rule":"excludeFromBento"}]
    """.utf8)
    let decoded = try JSONDecoder().decode(ApplicationRuleSet.self, from: json)
    #expect(decoded.entries.map(\.isEnabled) == [true, true])
    #expect(decoded.rule(for: safari) == .ignoreEverywhere)
    // Enabled rules encode exactly as before, so the file does not change.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    #expect(String(decoding: try encoder.encode(decoded), as: UTF8.self) == """
    [{"bundleIdentifier":"com.apple.Safari","rule":"ignoreEverywhere"},{"bundleIdentifier":"com.figma.Desktop","rule":"excludeFromBento"}]
    """)
}

@Test func aDisabledRuleSurvivesARoundTrip() throws {
    var rules = ApplicationRuleSet()
    rules.set(.excludeFromBento, for: figma)
    rules.set(.ignoreEverywhere, for: safari)
    rules.setEnabled(false, for: safari)
    let data = try JSONEncoder().encode(rules)
    #expect(String(decoding: data, as: UTF8.self).contains(#""isEnabled":false"#))
    let decoded = try JSONDecoder().decode(ApplicationRuleSet.self, from: data)
    #expect(decoded == rules)
    #expect(!decoded.isEnabled(for: safari))
    #expect(decoded.isEnabled(for: figma))
}

// MARK: - Picking an application to rule

private func candidate(_ bundleIdentifier: String, _ name: String) -> ApplicationRuleCandidate {
    ApplicationRuleCandidate(bundleIdentifier: bundleIdentifier, name: name)
}

private let betterTile = "com.lmc.BetterTile"

// MARK: - Configuration integration

@Test func aConfigurationWithoutRulesMigratesToTheDefaults() throws {
    let decoded = try JSONDecoder().decode(
        BetterTileConfiguration.self,
        from: Data(#"{"schemaVersion":8}"#.utf8)
    )
    #expect(decoded.applicationRules.isEmpty)
    #expect(decoded.keyboardShortcutsEnabled, "shortcuts stay on for existing installations")
}

@Test func changingRulesOrTheShortcutToggleIsARuntimeChange() {
    var withRule = BetterTileConfiguration()
    withRule.applicationRules.set(.ignoreEverywhere, for: safari)
    #expect(ConfigurationChangeSet.between(BetterTileConfiguration(), withRule).contains(.applicationRules))

    var withoutShortcuts = BetterTileConfiguration()
    withoutShortcuts.keyboardShortcutsEnabled = false
    #expect(ConfigurationChangeSet.between(BetterTileConfiguration(), withoutShortcuts).contains(.shortcuts))
}
