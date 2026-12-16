/// Presentation only: no TCC calls, Keychain values or stored preferences.
public enum FirstRunChecklist {
    public enum Key: Sendable { case registered, missing, unavailable }
    public enum Engine: Sendable {
        case gemini(Key)
        case amiVoice(Key)
        case apple(needsSpeechPermission: Bool)
    }
    public enum State: Equatable, Sendable {
        case checked, action, pending, optional
    }
    public struct Step: Equatable, Sendable, Identifiable {
        public let id: String
        public let text: String
        public let action: String
        public let state: State
    }

    public static func steps(engine: Engine, mic: Int, requesting: Bool, autoPaste: Bool,
                             accessibility: Bool, post: Bool) -> [Step] {
        var rows = [Step]()
        func add(_ id: String, _ text: String, _ action: String, _ state: State) {
            rows.append(Step(id: id, text: text, action: action, state: state))
        }
        func cloud(_ provider: String, _ key: Key, _ id: String) {
            add("engine", "認識方法：\(provider)（クラウド）", "認識方法を変更", .checked)
            switch key {
            case .registered:
                add(id, "\(provider) APIキー：登録済み。接続は未確認です。", "登録内容の管理", .checked)
            case .missing:
                add(id, "\(provider) APIキー：未登録。端末内で使うならAppleに切り替えてください。", "キーを登録", .action)
            case .unavailable:
                add(id, "\(provider) APIキー：確認できません。キーチェーンの状態をご確認ください。", "登録状態を確認", .action)
            }
        }
        switch engine {
        case .gemini(let key): cloud("Gemini", key, "apikey")
        case .amiVoice(let key): cloud("AmiVoice", key, "amivoice-apikey")
        case .apple(let needsPermission):
            add("engine", "認識方法：Apple（端末内）。認識用APIキーは不要です。", "認識方法を変更", .checked)
            if needsPermission {
                add("permission-guide", "Appleの音声認識：マイクとは別の許可が必要です。", "音声認識の案内へ", .action)
            }
        }
        if requesting {
            add("microphone", "マイク：macOSの応答を待っています。", "確認中", .pending)
        } else {
            switch mic {
            case 3: add("microphone", "マイク：許可済み", "マイクの設定へ", .checked)
            case 0: add("microphone", "マイク：未設定。権限画面で「許可を求める」を押してください。", "マイクの許可へ", .action)
            case 1: add("microphone", "マイク：利用制限あり。管理者にご確認ください。", "制限の確認へ", .action)
            case 2: add("microphone", "マイク：拒否されています。システム設定で許可してください。", "対処方法へ", .action)
            default: add("microphone", "マイク：状態を確認できません。", "権限の確認へ", .action)
            }
        }
        if autoPaste {
            add("accessibility", accessibility ? "アクセシビリティ：許可済み" : "アクセシビリティ：先に入力先へのアクセスを許可してください。",
                "アクセス権限へ", accessibility ? .checked : .action)
            add("post", post ? "文字入力操作：許可済み" :
                (accessibility ? "文字入力操作：許可が必要です。" : "文字入力操作：アクセス許可の後で確認してください。"),
                "文字入力の権限へ", post ? .checked : (accessibility ? .action : .pending))
        } else {
            let access = accessibility ? "許可済み" : "未許可"
            let input = post ? "許可済み" : "未許可"
            add("autopaste", "自動入力：オフ。履歴からコピーできます。アクセシビリティ：\(access)／文字入力操作：\(input)（どちらも任意）。",
                "自動入力の設定へ", .optional)
        }
        return rows
    }
}
