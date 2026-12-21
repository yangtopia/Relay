import Foundation

@main struct DriverTest {
    static func main() async throws {
        let file = try await BlackHoleInstaller.download()
        defer { try? FileManager.default.removeItem(at:file.deletingLastPathComponent()) }
        var data = try Data(contentsOf:file)
        precondition(BlackHoleInstaller.verified(data))
        data[0] ^= 1
        precondition(!BlackHoleInstaller.verified(data))
        precondition(!BlackHoleInstaller.verified(Data()))
        print("PASS verified official package and rejected modified data. Installer was not launched.")
    }
}
