import Translation
import Foundation
@main struct CheckTranslation {
    static func main() async throws {
        for (from,to,line) in [("en","ko","The weather is beautiful today."), ("ko","en","오늘은 날씨가 정말 좋습니다.")] {
            let a = Locale.Language(identifier:from), b = Locale.Language(identifier:to)
            guard await LanguageAvailability().status(from:a,to:b) == .installed else {
                print("Translation assets pending")
                exit(2)
            }
            let session = TranslationSession(installedSource:a,target:b)
            let output = try await session.translate(line).targetText
            print(line,"→",output)
            precondition(!output.isEmpty && output != line)
        }
    }
}
