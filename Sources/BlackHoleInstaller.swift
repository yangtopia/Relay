#if !APP_STORE
import Foundation
import CryptoKit

// Only requested by the user. The installer is downloaded from the publisher,
// verified locally, and opened by macOS. Relay never asks for admin privileges.
enum BlackHoleInstaller {
    static let package = URL(string:"https://existential.audio/downloads/BlackHole2ch-0.7.1.pkg")!
    private static let digest = "57b540f27a3e29c37e310e01bee0fdfab76733087e47f997ef9dccf851400dcf"

    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ reason:String) { errorDescription = reason }
    }

    static func verified(_ data: Data) -> Bool {
        data.count == 103021 && SHA256.hash(data:data).map { String(format:"%02x",$0) }.joined() == digest
    }

    static func download() async throws -> URL {
        let session = URLSession(configuration:.ephemeral)
        defer { session.invalidateAndCancel() }
        let (tmp, response) = try await session.download(for:URLRequest(url:package,timeoutInterval:35))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200, http.url == package,
              try tmp.resourceValues(forKeys:[.fileSizeKey]).fileSize == 103021,
              verified(try Data(contentsOf:tmp)) else {
            throw Failure("설치 파일을 확인할 수 없어 중단했습니다.")
        }
        let manager = FileManager.default
        let dir = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try manager.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        let file = dir.appendingPathComponent(package.lastPathComponent)
        do {
            try manager.moveItem(at:tmp,to:file)
            let verify = Process()
            verify.executableURL = URL(fileURLWithPath:"/usr/sbin/spctl")
            verify.arguments = ["--assess","--type","install",file.path]
            try verify.run()
            verify.waitUntilExit()
            guard verify.terminationStatus == 0 else {
                throw Failure("macOS가 설치 파일의 서명을 승인하지 않았습니다.")
            }
            try Task.checkCancellation()
            return file
        } catch {
            try? manager.removeItem(at:dir)
            throw error
        }
    }
}
#endif
