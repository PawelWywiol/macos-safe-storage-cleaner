import Foundation

/// What one profile would actually do, resolved against a scan.
public struct ProfilePlan: Sendable {
    public let findings: [Finding]
    public let sweeps: [SweepInstruction]

    public var reclaimableBytes: Int64 {
        findings.reduce(0) { $0 + $1.reclaimableBytes }
            + sweeps.reduce(0) { $0 + $1.candidate.reclaimableBytes }
    }

    public var isEmpty: Bool { findings.isEmpty && sweeps.isEmpty }
}

/// Turns a saved selection into concrete work.
///
/// Lives in Core rather than in the panel because it is the step where a profile stops being a
/// list of identifiers and becomes a list of directories to delete. That is logic, not
/// presentation, and it needs tests that do not require an `NSApplication`.
public enum ProfilePlanner {

    public static func plan(
        for profile: CleanupProfile,
        findings: [Finding],
        sweeps: [String: SweepResult],
        catalog: SweepCatalog,
        now: Date = Date()
    ) -> ProfilePlan {
        let selected = findings.filter { profile.ruleIDs.contains($0.id) && $0.isActionable }

        // The age gate belongs to the profile, not to the sweep: two profiles may look at the
        // same folder with different ideas of how recently "in use" means.
        let gate = AgeGate(minimumAgeInDays: profile.minimumProjectAgeInDays)
        let instructions =
            profile.projectRoots
            .compactMap { sweeps[$0] }
            .flatMap(\.candidates)
            .filter { profile.sweepIDs.contains($0.targetID) }
            .filter { gate.permits(modifiedAt: $0.measurement.newestModification, now: now) }
            .compactMap { candidate in
                // A candidate whose target has left the catalog cannot be justified any more,
                // so it is dropped rather than acted on with a missing rule.
                catalog.target(id: candidate.targetID)
                    .map { SweepInstruction(target: $0, candidate: candidate) }
            }

        return ProfilePlan(findings: selected, sweeps: instructions)
    }

    /// Which folders need sweeping and for what, across every profile. Each folder appears once,
    /// with the union of everything any profile asks of it — sweeping the same tree twice for
    /// two profiles would double a scan that already dominates the run.
    public static func sweepWork(for profiles: [CleanupProfile]) -> [String: Set<String>] {
        var work: [String: Set<String>] = [:]
        for profile in profiles where !profile.sweepIDs.isEmpty {
            for root in profile.projectRoots {
                work[root, default: []].formUnion(profile.sweepIDs)
            }
        }
        return work
    }
}
