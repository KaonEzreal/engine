import Foundation

struct LoopSample: Codable {
    let file: String
    let rpm: Double
}

struct VehicleSpec: Codable {
    let gearRatios: [Double]
    let finalDrive: Double
    let tireCircumferenceM: Double
    let idleRpm: Double
    let redlineRpm: Double
}

/// SoundPacks/<id>/pack.json 하나 = 차량 사운드 하나
struct SoundPack: Codable, Identifiable {
    let id: String
    let displayName: String
    let category: String
    let description: String
    let on: [LoopSample]       // 가속(부하) 루프
    let off: [LoopSample]      // 감속(오버런) 루프
    let upshift: String?
    let downshift: String?     // 회전수 보상(블립)
    let crackles: [String]     // 감속 시 팝·크래클
    let popRate: Double
    let vehicle: VehicleSpec
    var folder: URL?

    enum CodingKeys: String, CodingKey {
        case id, displayName, category, description, on, off, upshift, downshift, crackles, popRate, vehicle
    }

    /// Xcode에 SoundPacks 폴더를 "Create folder references"(파란 폴더)로 추가해야 함
    static func loadAll() -> [SoundPack] {
        guard let root = Bundle.main.url(forResource: "SoundPacks", withExtension: nil),
              let dirs = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        else { return [] }
        return dirs.sorted { $0.lastPathComponent < $1.lastPathComponent }.compactMap { dir -> SoundPack? in
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("pack.json")),
                  var pack = try? JSONDecoder().decode(SoundPack.self, from: data) else { return nil }
            pack.folder = dir
            return pack
        }
    }
}
