import Foundation

/// Published facts about each Apple silicon Mac chip, for what macOS can't tell
/// an app: how many dies, the Neural Engine size, peak memory bandwidth.
/// Core counts and names for *this* Mac always come from macOS itself; the
/// level lists here are only used to preview other chips.
/// Sources: Apple newsroom and tech specs, Eclectic Light, Wikipedia,
/// and community sysctl dumps (researched December 2026, top configuration of each chip).
struct ChipSpec {
    struct Level { let name: String; let cores: Int; let clusters: Int; let l2MB: Int? }

    let name: String
    let levels: [Level]
    let gpuCores: Int
    let neuralCores: Int          // 16 per Neural Engine unit
    let bandwidth: String         // Apple's published peak
    /// How the silicon is built: one die; a CPU die beside a GPU die (M5 Pro, Max);
    /// or two packages joined by UltraFusion (every Ultra).
    let split: Bool
    let packages: Int
    let gpuNeuralAccelerators: Bool
    let slcMB: Int?

    var dies: Int { packages * (split ? 2 : 1) }
    var neuralUnits: Int { max(1, neuralCores / 16) }
}

enum ChipCatalog {
    private static func L(_ n: String, _ c: Int, _ cl: Int, _ l2: Int?) -> ChipSpec.Level { .init(name: n, cores: c, clusters: cl, l2MB: l2) }
    private static let P = "Performance", E = "Efficiency", S = "Super"

    static let all: [ChipSpec] = [
        ChipSpec(name: "Apple M1", levels: [L(P, 4, 1, 12), L(E, 4, 1, 4)], gpuCores: 8, neuralCores: 16, bandwidth: "68 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 8),
        ChipSpec(name: "Apple M1 Pro", levels: [L(P, 8, 2, 12), L(E, 2, 1, 4)], gpuCores: 16, neuralCores: 16, bandwidth: "200 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 24),
        ChipSpec(name: "Apple M1 Max", levels: [L(P, 8, 2, 12), L(E, 2, 1, 4)], gpuCores: 32, neuralCores: 16, bandwidth: "400 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 48),
        ChipSpec(name: "Apple M1 Ultra", levels: [L(P, 16, 4, 12), L(E, 4, 2, 4)], gpuCores: 64, neuralCores: 32, bandwidth: "800 GB/s", split: false, packages: 2, gpuNeuralAccelerators: false, slcMB: 96),
        ChipSpec(name: "Apple M2", levels: [L(P, 4, 1, 16), L(E, 4, 1, 4)], gpuCores: 10, neuralCores: 16, bandwidth: "100 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 8),
        ChipSpec(name: "Apple M2 Pro", levels: [L(P, 8, 2, 16), L(E, 4, 1, 4)], gpuCores: 19, neuralCores: 16, bandwidth: "200 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 24),
        ChipSpec(name: "Apple M2 Max", levels: [L(P, 8, 2, 16), L(E, 4, 1, 4)], gpuCores: 38, neuralCores: 16, bandwidth: "400 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: 48),
        ChipSpec(name: "Apple M2 Ultra", levels: [L(P, 16, 4, 16), L(E, 8, 2, 4)], gpuCores: 76, neuralCores: 32, bandwidth: "800 GB/s", split: false, packages: 2, gpuNeuralAccelerators: false, slcMB: 96),
        ChipSpec(name: "Apple M3", levels: [L(P, 4, 1, 16), L(E, 4, 1, 4)], gpuCores: 10, neuralCores: 16, bandwidth: "100 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M3 Pro", levels: [L(P, 6, 1, 16), L(E, 6, 1, 4)], gpuCores: 18, neuralCores: 16, bandwidth: "150 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M3 Max", levels: [L(P, 12, 2, 16), L(E, 4, 1, 4)], gpuCores: 40, neuralCores: 16, bandwidth: "400 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M3 Ultra", levels: [L(P, 24, 4, 16), L(E, 8, 2, 4)], gpuCores: 80, neuralCores: 32, bandwidth: "819 GB/s", split: false, packages: 2, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M4", levels: [L(P, 4, 1, 16), L(E, 6, 1, nil)], gpuCores: 10, neuralCores: 16, bandwidth: "120 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M4 Pro", levels: [L(P, 10, 2, 16), L(E, 4, 1, 4)], gpuCores: 20, neuralCores: 16, bandwidth: "273 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M4 Max", levels: [L(P, 12, 2, 16), L(E, 4, 1, 4)], gpuCores: 40, neuralCores: 16, bandwidth: "546 GB/s", split: false, packages: 1, gpuNeuralAccelerators: false, slcMB: nil),
        ChipSpec(name: "Apple M5", levels: [L(S, 4, 1, 16), L(E, 6, 1, 6)], gpuCores: 10, neuralCores: 16, bandwidth: "153 GB/s", split: false, packages: 1, gpuNeuralAccelerators: true, slcMB: nil),
        ChipSpec(name: "Apple M5 Pro", levels: [L(S, 6, 1, 16), L(P, 12, 2, 8)], gpuCores: 20, neuralCores: 16, bandwidth: "307 GB/s", split: true, packages: 1, gpuNeuralAccelerators: true, slcMB: nil),
        ChipSpec(name: "Apple M5 Max", levels: [L(S, 6, 1, 16), L(P, 12, 2, 8)], gpuCores: 40, neuralCores: 16, bandwidth: "614 GB/s", split: true, packages: 1, gpuNeuralAccelerators: true, slcMB: nil),
        ChipSpec(name: "Apple M5 Ultra", levels: [L(S, 12, 2, 16), L(P, 24, 4, 8)], gpuCores: 80, neuralCores: 32, bandwidth: "1.2 TB/s", split: true, packages: 2, gpuNeuralAccelerators: true, slcMB: nil),
        ChipSpec(name: "Apple M6", levels: [L(S, 2, 1, 20), L(P, 4, 1, 20), L(E, 6, 1, 8)], gpuCores: 12, neuralCores: 32, bandwidth: "153–170 GB/s", split: false, packages: 1, gpuNeuralAccelerators: true, slcMB: nil),
    ]

    static func spec(for chip: String) -> ChipSpec? { all.first { $0.name == chip } }

    /// A ChipInfo for previewing a chip this Mac doesn't have.
    static func previewInfo(_ s: ChipSpec) -> ChipInfo {
        var i = ChipInfo()
        i.chip = s.name
        i.product = "Preview"
        var first = s.levels.reduce(0) { $0 + $1.cores }
        i.levels = s.levels.enumerated().map { k, l in
            first -= l.cores
            return CoreLevel(index: k, name: l.name, cores: l.cores, clusters: l.clusters, l2MB: l.l2MB, firstCPU: first)
        }
        i.gpuCores = s.gpuCores
        return i
    }
}
