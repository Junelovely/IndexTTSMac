import Foundation

@main struct Unit {
    static func main() throws {
        precondition(Mix.percent(1 - 0.33) == 67)
        precondition(Script.issue("。！？……") != nil && Script.issue("０８") == nil)
        precondition(Script.issue(String(repeating:"中",count:12001)) != nil)
        var calls = [String](), seeds = [UInt64](), events = [String]()
        let joined = try Synthesis.join(parts:["甲","乙","丙"],gapFrames:1,seed:42,progress:{ events.append($0) }) { part,seed in
            calls.append(part)
            seeds.append(seed)
            if part == "乙" && calls.count == 2 { return [] }
            if part == "乙" && calls.count == 3 { return [.nan] }
            return [Float(calls.count)]
        }
        precondition(joined == [1,0,4,0,5] && calls == ["甲","乙","乙","乙","丙"])
        precondition(Set(seeds).count == 5 && events.filter { $0.contains("重新采样") }.count == 2)
        var attempts = 0
        do {
            _ = try Synthesis.join(parts:["甲","乙"],gapFrames:0,seed:nil,progress:{ _ in }) { _,_ in
                attempts += 1
                return [0]
            }
            fatalError("必须报告重试失败")
        } catch let e as Failure { precondition(e.message.contains("第 1 段") && attempts == 3) }
        attempts = 0
        do {
            _ = try Synthesis.join(parts:["甲"],gapFrames:0,seed:0,cancelled:{ attempts > 0 },progress:{ _ in }) { _,_ in
                attempts += 1
                return []
            }
            fatalError("必须响应取消")
        } catch is CancellationError { precondition(attempts == 1) }
        attempts = 0
        do {
            _ = try Synthesis.join(parts:["甲"],gapFrames:0,seed:0,progress:{ _ in }) { _,_ in
                attempts += 1
                throw Failure("不可重试")
            }
            fatalError("必须传播错误")
        } catch let e as Failure { precondition(e.message == "不可重试" && attempts == 1) }
        print("PASS · 单段换种重试、不重复拼接、取消、耗尽和不可重试错误、原声百分比")
        let cases = [
            ("第1，234章","第一,二百三十四章"),
            ("08:05:30","八点零五分三十秒"),
            ("10:00:02","十点零分零二秒"),
            ("23:59:59","二十三点五十九分五十九秒"),
            ("24:10:05","二十四:十:零五"),
            ("¥1000000000","十亿元"),
            ("1,000,000,000元","十亿元"),
            ("编号001234","编号零零一二三四"),
            ("2026年12月30日，AI 配音 ￥1,280.50", "二零二六年十二月三十日,AI 配音 一千二百八十点五零元"),
            ("2025-01-02 08:05", "二零二五年一月二日 八点零五分"),
            ("M4 Pro 提升12.5%", "M四 Pro 提升百分之十二点五"),
            ("电话13812345678", "电话一三八一二三四五六七八"),
            ("$32.1，-3%", "三十二点一美元,负百分之三"),
        ]
        for (input,expected) in cases {
            let actual = Script.normalize(input)
            guard actual == expected else { throw Failure("读法错误 \(input) -> \(actual)") }
        }
        let s = String(repeating: "明天的天气很好，欢迎来到上海。",count: 45)
        let parts = Script.split(s)
        precondition(parts.joined() == s && parts.allSatisfy { $0.count <= 55 })
        precondition(Script.split("甲\n乙") == ["甲","乙"])
        var voice = [Float](repeating: 0,count:192)
        var styles = [Float](repeating: 0,count:73*192)
        var bank = [Float](repeating: 0,count:73*1280)
        voice[1] = 1
        styles[192+1] = 1
        styles[3*192+1] = 1
        bank[1280] = 2
        bank[3*1280] = 4
        for (levels,expected,residual): ([Float],Float,Float) in [
            ([0,0],0,1),([0.25,0.5],2.5,0.25),([1,1],3,0)] {
            let (v,r) = try Mix.blend(levels + Array(repeating:0,count:6),voice:voice,styles:styles,bank:bank)
            precondition(v[0] == expected && r == residual)
        }
        let level: [Float] = [1,1,0,0,0,0,0,0]
        let rows = Mix.rows(seed:42)
        precondition(Mix.validRows(rows) && rows == Mix.rows(seed:42) && rows != Mix.rows(seed:43))
        for i in 0..<73 { bank[i*1280] = Float(i) }
        let (mixed,remainder) = try Mix.blend(level,voice:voice,styles:styles,bank:bank,strength:0.6,rows:rows)
        precondition(abs(mixed[0] - 0.3*Float(rows[0]+3+rows[1])) < 0.0001)
        precondition(remainder == Mix.weights(level,strength:0.6).1 && Mix.percent(remainder) == 40)
        var j = Job(model:URL(fileURLWithPath:"/test"),voice:URL(fileURLWithPath:"/demo"),levels:level,
                    script:"你好",seed:42,output:URL(fileURLWithPath:"/temp"),randomEmotion:true,emotionRows:rows)
        try j.validate()
        let bad = [Parameters(temperature:0),Parameters(topK:1),Parameters(topP:1.1),Parameters(repetitionPenalty:21),Parameters(maxTextTokensPerSegment:31)]
        for param in bad {
            j.parameters = param
            do { try j.validate(); fatalError("未拦截无效参数") } catch is Failure {}
        }
        print("PASS · 情绪原型按种子抽样、矩阵融合、强度与余量、五项参数越界")
        print("PASS · 日期、金额、百分比、电话、中英混读、分段、情绪选择及归一化")
    }
}
