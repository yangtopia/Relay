import AppKit
import CoreMedia
import NaturalLanguage

// Progressive results can be entirely reworded. Only overlapping, uncommitted
// speech is a revision; two separate utterances can contain the same words.
struct CaptionSequence {
    private var pending: CMTimeRange?
    mutating func revision(for range: CMTimeRange, final: Bool) -> Bool {
        defer { pending = final ? nil : range }
        guard let pending, pending.isValid, range.isValid else { return false }
        return range.start == pending.start ||
            (range.start < pending.end && pending.start < range.end)
    }
}

enum CaptionLayout {
    static func sentences(_ text: String) -> [String] {
        let tokenizer = NLTokenizer(unit:.sentence)
        tokenizer.setLanguage(.korean)
        tokenizer.string = text
        return tokenizer.tokens(for:text.startIndex..<text.endIndex).map {
            text[$0].trimmingCharacters(in:.whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    static func rows(_ text: String, limit: CGFloat, font: NSFont) -> [String] {
        func width(_ s: String) -> CGFloat {
            (s as NSString).size(withAttributes:[.font:font]).width
        }
        if width(text) <= limit { return [text] }
        var result = [String]()
        let parts = sentences(text)
        for sentence in parts.isEmpty ? [text] : parts {
            if width(sentence) <= limit {
                if let previous = result.last, width(previous + " " + sentence) <= limit {
                    result[result.count-1] = previous + " " + sentence
                } else { result.append(sentence) }
                continue
            }

            // Minimize breaks first, then prefer balanced rows and pauses.
            // Keep dependent nouns and their modifiers together when possible.
            let words = sentence.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            let n = words.count
            let widths = words.map(width)
            let space = width(" ")
            let bound: Set<String> = ["수","것","것을","것이","게","때","때문에","줄","데","뿐","등","중","위해","있습니다.","있어요.","없습니다."]
            var costs = [CGFloat](repeating:.infinity,count:n+1)
            var next = [Int](repeating:n,count:n)
            costs[n] = 0
            for i in (0..<n).reversed() {
                var used: CGFloat = 0
                for j in i..<n {
                    used += widths[j] + (i == j ? 0 : space)
                    if used > limit && j != i { break }
                    let gap = max(0, 1-used/limit)
                    var cost = costs[j+1] + 8 + gap*gap*4
                    if j+1 < n {
                        let word = words[j]
                        if word.last.map({ ",;:，、—".contains($0) }) == true { cost -= 0.85 }
                        else if ["지만","는데","하고","해서","라면","으며"].contains(where:word.hasSuffix) { cost -= 0.35 }
                        if bound.contains(words[j+1]) { cost += 1.8 }
                    }
                    if j == i && gap > 0.55 { cost += 1.4 }
                    if cost < costs[i] { costs[i] = cost; next[i] = j+1 }
                }
            }
            var start = 0
            while start < n {
                let end = next[start]
                result.append(words[start..<end].joined(separator:" "))
                start = end
            }
        }
        return result
    }

    // Compare words before layout so a change in wrapping never flashes text.
    static func changes(from old: String, to displayed: String) -> [NSRange] {
        let before = old.split(whereSeparator: { $0.isWhitespace })
        let after = displayed.split(whereSeparator: { $0.isWhitespace })
        guard !before.isEmpty, !after.isEmpty, before != after else { return [] }
        let completed = old.last.map { ".!?。！？".contains($0) } ?? false
        if completed && after.starts(with:before) { return [] }
        let diff = after.difference(from:before)
        var indices = diff.insertions.compactMap { change -> Int? in
            if case .insert(let i,_,_) = change { return i }
            return nil
        }
        if indices.isEmpty, case .remove(let i,_,_)? = diff.removals.first {
            indices = [min(i,after.count-1)]
        }
        return indices.map { NSRange(after[$0].startIndex..<after[$0].endIndex, in:displayed) }
    }
}

// A speech result can contain multiple sentences, or revise the entire
// tentative segment. Keep the preceding segment's tail for re-segmentation.
struct CaptionHistory {
    private var preceding: String?
    private var segmentCount = 0
    private var hiddenSentences = 0
    private(set) var previous: String?
    private(set) var current = ""

    @discardableResult
    mutating func accept(_ text: String, revision: Bool, newSpeaker: Bool = false, replacing: Int = 0) -> Bool {
        // Both visible lines may belong to the retracted part of a long turn.
        if replacing > 1 { preceding = nil; hiddenSentences = 0 }
        let sentences = CaptionLayout.sentences(text)
        // A progressive ASR segment can straddle two speakers. Keep its
        // old prefix hidden when the same segment is subsequently revised.
        if newSpeaker { hiddenSentences = max(0,sentences.count-1) }
        else if !revision { hiddenSentences = 0 }
        let count = max(1, sentences.count-hiddenSentences)
        if !revision { preceding = current.isEmpty ? nil : current }
        let advance = !current.isEmpty && (!revision || count > segmentCount)
        previous = count > 1 ? sentences[sentences.count - 2] : preceding
        current = sentences.last ?? text
        segmentCount = count
        return advance
    }
}
