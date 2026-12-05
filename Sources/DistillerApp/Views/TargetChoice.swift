import DistillerCore

/// The workshop's "Built for" choices, which set a recipe's optional `target` (the Macs a
/// configuration is built for; part of its configuration ID).
enum MemoryTarget: String, CaseIterable, Identifiable {
    case any, upTo8, upTo16, atLeast16, atLeast32, atLeast64, atLeast128
    var id: Self { self }

    var label: String {
        switch self {
        case .any: return "Any amount"
        case .upTo8: return "8 GB or less"
        case .upTo16: return "16 GB or less"
        case .atLeast16: return "16 GB or more"
        case .atLeast32: return "32 GB or more"
        case .atLeast64: return "64 GB or more"
        case .atLeast128: return "128 GB or more"
        }
    }

    var bounds: (min: Int?, max: Int?) {
        switch self {
        case .any: return (nil, nil)
        case .upTo8: return (nil, 8)
        case .upTo16: return (nil, 16)
        case .atLeast16: return (16, nil)
        case .atLeast32: return (32, nil)
        case .atLeast64: return (64, nil)
        case .atLeast128: return (128, nil)
        }
    }

    /// The choice matching a recipe's target; a target written by hand that isn't one of these
    /// is kept as it is (`nil`).
    init?(_ target: RecipeTarget?) {
        guard let match = Self.allCases.first(where: { $0.bounds.min == target?.minMemoryGB && $0.bounds.max == target?.maxMemoryGB }) else { return nil }
        self = match
    }
}

enum ChipTarget: String, CaseIterable, Identifiable {
    case any, base, pro, max, ultra, proOrBetter, maxOrUltra
    var id: Self { self }

    var tiers: [String]? {
        switch self {
        case .any: return nil
        case .base: return ["Base"]
        case .pro: return ["Pro"]
        case .max: return ["Max"]
        case .ultra: return ["Ultra"]
        case .proOrBetter: return ["Pro", "Max", "Ultra"]
        case .maxOrUltra: return ["Max", "Ultra"]
        }
    }

    var label: String {
        switch self {
        case .any: return "Any chip"
        case .base: return "Base chips (M1, M2…)"
        case .pro: return "Pro chips"
        case .max: return "Max chips"
        case .ultra: return "Ultra chips"
        case .proOrBetter: return "Pro, Max or Ultra"
        case .maxOrUltra: return "Max or Ultra"
        }
    }

    init?(_ target: RecipeTarget?) {
        let tiers = target?.chipTier.map { Set($0) }
        guard let match = Self.allCases.first(where: { $0.tiers.map { Set($0) } == tiers }) else { return nil }
        self = match
    }
}

extension RecipeTarget {
    /// A target from the workshop's choices, keeping fields they don't cover (GPU cores); nil for any Mac.
    static func from(memory: MemoryTarget, chip: ChipTarget, keeping old: RecipeTarget?) -> RecipeTarget? {
        let target = RecipeTarget(minMemoryGB: memory.bounds.min, maxMemoryGB: memory.bounds.max, chipTier: chip.tiers, minGPUCores: old?.minGPUCores)
        return target.isEmpty ? nil : target
    }
}
