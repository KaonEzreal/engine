//  CustomSoundStore.swift
//  '내 사운드': 가져온 오디오 파일을 앱 Documents/sounds/ 에 저장하고 목록을 UserDefaults 에 둔다.

import Foundation
import AVFoundation

final class CustomSoundStore: ObservableObject {

    @Published private(set) var items: [CustomSoundItem] = []

    private let key = "customSounds"
    private let d = UserDefaults.standard

    init() { load() }

    private var dir: URL {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let u = docs.appendingPathComponent("sounds", isDirectory: true)
        if !FileManager.default.fileExists(atPath: u.path) {
            try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        }
        return u
    }

    func fileURL(_ item: CustomSoundItem) -> URL {
        dir.appendingPathComponent(item.fileName)
    }

    private func load() {
        guard let data = d.data(forKey: key),
              let list = try? JSONDecoder().decode([CustomSoundItem].self, from: data) else { return }
        items = list
    }

    private func save() {
        if let data = try? JSONEncoder().encode(items) { d.set(data, forKey: key) }
    }

    /// 파일 선택기에서 받은 URL 을 앱 안으로 복사하고 목록에 추가
    func add(from src: URL) throws -> CustomSoundItem {
        let needsStop = src.startAccessingSecurityScopedResource()
        defer { if needsStop { src.stopAccessingSecurityScopedResource() } }

        let id = "c_\(Int(Date().timeIntervalSince1970 * 1000))"
        var ext = src.pathExtension.lowercased()
        if ext.isEmpty { ext = "m4a" }
        let fileName = "\(id).\(ext)"
        let dst = dir.appendingPathComponent(fileName)

        let data = try Data(contentsOf: src)
        try data.write(to: dst, options: .atomic)

        // 재생 가능한지 확인
        guard (try? AVAudioFile(forReading: dst)) != nil else {
            try? FileManager.default.removeItem(at: dst)
            throw CustomSoundError.decodeFailed
        }

        let base = src.deletingPathExtension().lastPathComponent
        let name = String(base.isEmpty ? "내 사운드" : base.prefix(24))
        let item = CustomSoundItem(id: id, name: name, baseRpm: 3000, redline: 7000, fileName: fileName)
        items.append(item)
        save()
        return item
    }

    func update(_ item: CustomSoundItem) {
        guard let i = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[i] = item
        save()
    }

    func delete(_ item: CustomSoundItem) {
        try? FileManager.default.removeItem(at: fileURL(item))
        items.removeAll { $0.id == item.id }
        save()
    }

    func item(id: String) -> CustomSoundItem? { items.first { $0.id == id } }
}
