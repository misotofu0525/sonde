import Foundation

@MainActor
@Observable
final class MachineStore {
    private static let fileName = "machines.json"

    private(set) var machines: [MachineProfile] = []

    init() {
        load()
    }

    func upsert(_ machine: MachineProfile) {
        if let idx = machines.firstIndex(where: { $0.id == machine.id }) {
            machines[idx] = machine
        } else {
            machines.append(machine)
        }
        save()
    }

    func delete(id: UUID) {
        machines.removeAll { $0.id == id }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        var reordered = machines
        let moving = source.map { reordered[$0] }
        for index in source.sorted(by: >) {
            reordered.remove(at: index)
        }
        let adjustedDestination = destination - source.filter { $0 < destination }.count
        reordered.insert(contentsOf: moving, at: max(0, min(adjustedDestination, reordered.count)))
        machines = reordered
        save()
    }

    #if DEBUG
    func replaceForDemo(_ demoMachines: [MachineProfile]) {
        self.machines = demoMachines
    }
    #endif

    private var storageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = base.appendingPathComponent("Collie", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(Self.fileName)
    }

    private func load() {
        guard let data = try? Data(contentsOf: storageURL),
              let decoded = try? JSONDecoder().decode([MachineProfile].self, from: data) else {
            return
        }
        machines = decoded
    }

    private func save() {
        let snapshot = machines
        let url = storageURL
        Task.detached(priority: .utility) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(snapshot) {
                try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            }
        }
    }
}
