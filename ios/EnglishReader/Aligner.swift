import Foundation

// MARK: - 段落訳を「英1文 → 日1文」に割り当てる
//
// 翻訳は段落まるごとで行う（前後の文脈が訳に反映されるように）。
// 返ってきた訳文を「。」で文に分け、英文の各文に長さの比率を手がかりに対応づける。
// 文の数が同じならほぼ 1対1 になり、訳側で2文が1文にまとまったときだけ 2対1 の組になる。
// （対訳コーパスでよく使われる Gale–Church 法を簡略化したもの）

enum Aligner {

    private static func enLength(_ s: String) -> Double {
        Double(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.count)
    }
    private static func jaLength(_ s: String) -> Double {
        Double(s.unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.punctuationCharacters.contains($0) }.count)
    }

    // (英文の文数, 訳文の文数) と、その組み合わせを選ぶときの罰点
    private static let moves: [(Int, Int, Double)] = [
        (1, 1, 0), (2, 1, 0.8), (1, 2, 0.8), (3, 1, 1.6), (1, 3, 1.6), (1, 0, 3.0)
    ]

    static func align(en: [String], ja: [String]) -> [TransGroup] {
        let whole = [TransGroup(count: en.count, ja: ja.joined())]
        if en.isEmpty { return [] }
        if ja.isEmpty { return whole }
        if en.count == 1 { return whole }

        let le = en.map(enLength), lj = ja.map(jaLength)
        let totalE = max(1, le.reduce(0, +)), totalJ = max(1, lj.reduce(0, +))
        let ratio = totalJ / totalE
        let n = en.count, m = ja.count
        let inf = Double.infinity
        var dp = Array(repeating: Array(repeating: inf, count: m + 1), count: n + 1)
        var back = Array(repeating: Array(repeating: (0, 0), count: m + 1), count: n + 1)
        dp[0][0] = 0
        for i in 0...n {
            for k in 0...m where dp[i][k] < inf {
                for (a, b, penalty) in moves where i + a <= n && k + b <= m {
                    let e = le[i..<(i + a)].reduce(0, +)
                    let j = lj[k..<(k + b)].reduce(0, +)
                    let cost = abs(log((j + 5) / (e * ratio + 5))) + penalty
                    if dp[i][k] + cost < dp[i + a][k + b] {
                        dp[i + a][k + b] = dp[i][k] + cost
                        back[i + a][k + b] = (a, b)
                    }
                }
            }
        }
        if dp[n][m] == inf { return whole }
        var groups: [TransGroup] = []
        var i = n, k = m
        while i > 0 || k > 0 {
            let (a, b) = back[i][k]
            if a == 0 && b == 0 { return whole }
            groups.append(TransGroup(count: a, ja: ja[(k - b)..<k].joined()))
            i -= a; k -= b
        }
        return groups.reversed()
    }
}
