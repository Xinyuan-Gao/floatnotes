import Foundation

@main
enum EvidenceCheck {
    static func main() {
        let figures: [Int: Set<String>] = [1: ["A1"], 2: ["B2"], 3: [], 4: ["LAST"]]
        let found = MultimodalEvidence.references(
            in: "图 1，图２·标注B2；图 4::LAST；图 5，图 4·标注BAD，图 0，图 123456，图 3。",
            figures: figures)
        precondition(found.map(\.number) == [1, 2, 4, 5, 4, 0, 123456, 3])
        precondition(found.map(\.locatable) == [true, true, true, false, false, false, false, true])
        precondition(found[1].annotationID == "B2")
        precondition(!MultimodalEvidence.references(in: "图 3", figures: [1: []]).contains(where: \.locatable))
        let malformed = MultimodalEvidence.references(in: "图 1#伪造，图 1::；图 2·标注不存在；图 3：左侧较清楚。", figures: figures)
        precondition(malformed.map(\.locatable) == [false, false, false, true])
        let normalized = MultimodalEvidence.sections(in: """
            尚未归类
            ## 单图可见事实
            事实
            **跨图差异**
            差异
            ### 推断
            推断正文
            ## 看不清之处
            小字
            """)
        precondition(normalized.map(\.title) == ["回答正文", "单图可见事实", "跨图差异", "推断", "看不清之处"])
        let legacy = MultimodalEvidence.sections(in: "开场\n## 单图事实\n图 1 的旧回复")
        precondition(legacy == [
            .init(title: "回答正文", body: "开场"),
            .init(title: "单图可见事实", body: "图 1 的旧回复")
        ])
        let portable = MultimodalEvidence.safeMarkdown(
            "图 1\n![old](attachments/local_original.png) [file](file:///Users/example/secret) <img src=x>\n")
        precondition(portable.contains("图 1"))
        for secret in ["local_original", "/Users/", "<img"] { precondition(!portable.contains(secret)) }
        print("PASS frozen figure indices, annotation IDs, invalid reference labels, streamed sections and portable output")
    }
}
