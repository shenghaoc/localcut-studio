import Testing
import Foundation
import CoreMedia
import LocalCutCore
@testable import LocalCut_Studio

@Suite("Caption word highlighting")
struct CaptionWordRangeTests {

    /// The highlighted substring for every word, in order.
    private func highlights(_ words: [String], in text: String) -> [String?] {
        let timings = words.enumerated().map { index, word in
            WordTiming(range: CMTimeRange(start: CMTime(value: CMTimeValue(index), timescale: 1),
                                          duration: CMTime(value: 1, timescale: 1)),
                       word: word)
        }
        return timings.indices.map { index in
            CaptionDrawing.wordRange(for: timings, index: index, in: text)
                .map { (text as NSString).substring(with: $0) }
        }
    }

    @Test("Chinese words highlight one at a time")
    func chinese() {
        let words = ["大家", "好，", "欢迎", "收看", "节目。"]
        #expect(highlights(words, in: "大家好，欢迎收看节目。") == words)
    }

    @Test("Single characters and repeated words match in order")
    func chineseRepeats() {
        let text = "好好学习，天天向上"
        #expect(highlights(["好", "好", "学习", "天", "天", "向上"], in: text)
                == ["好", "好", "学习，", "天", "天", "向上"])
        let words = [("好", 0), ("好", 1)].map { word, start in
            WordTiming(range: CMTimeRange(start: CMTime(value: CMTimeValue(start), timescale: 1),
                                          duration: CMTime(value: 1, timescale: 1)), word: word)
        }
        #expect(CaptionDrawing.wordRange(for: words, index: 0, in: "好好")?.location == 0)
        #expect(CaptionDrawing.wordRange(for: words, index: 1, in: "好好")?.location == 1)
    }

    @Test("Mixed Chinese and English lines highlight each word")
    func mixed() {
        let words = ["我们", "用", "iPhone", "拍", "一个", "Vlog，", "然后", "上传"]
        #expect(highlights(words, in: "我们用 iPhone拍一个 Vlog，然后上传") == words)
    }

    @Test("English keeps whole whitespace tokens, punctuation included")
    func english() {
        #expect(highlights(["Hello", "there", "it's", "me"], in: "Hello, there — it's me!").first == "Hello,")
        #expect(highlights(["go", "going", "gone"], in: "go going gone.") == ["go", "going", "gone."])
    }

    @Test("Correcting an English word keeps its highlight")
    func correctedEnglish() {
        #expect(highlights(["hello", "wrld", "again"], in: "hello world again") == ["hello", "world", "again"])
    }

    @Test("A corrected word keeps its highlight when a later word is deleted")
    func correctedAndShortened() {
        #expect(highlights(["hello", "wrld", "again"], in: "hello world") == ["hello", "world", nil])
    }

    @Test("Deleting a repeated word leaves the later ones in place")
    func deletedRepeat() {
        #expect(highlights(["今天", "我们", "今天", "休息"], in: "我们今天休息") == [nil, "我们", "今天", "休息"])
        #expect(highlights(["so", "we", "so", "rest."], in: "we so rest.") == [nil, "we", "so", "rest"])
    }

    @Test("Editing a Chinese line only loses the edited word")
    func editedChinese() {
        #expect(highlights(["今天", "天汽", "很", "好"], in: "今天天气很好") == ["今天", nil, "很", "好"])
    }

    @Test("A removed English word never matches inside another word")
    func removedEnglishWord() {
        #expect(highlights(["I", "go", "go", "going"], in: "I am going") == ["I", nil, nil, "going"])
    }

    @Test("An out-of-range index has no highlight")
    func outOfRange() {
        #expect(CaptionDrawing.wordRange(for: [], index: 0, in: "你好") == nil)
    }
}
