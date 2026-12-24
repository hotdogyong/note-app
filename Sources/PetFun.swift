import Foundation

// PetFun.swift（v12.17.74，使用者：寵物再多加幾個好玩的功能）：台詞和規則，只用 Foundation，可以在 Mac 上單獨編譯測試。
// ・兩隻一起出來時的對話（PetDuo）　・出門帶回來的東西和圖鑑（PetTreasure）　・節日、考試那幾天（PetDays）　・寵物日記（PetDiary）
// 台詞全部照個性自己寫，不抄原作。{我}＝牠怎麼叫自己、{你}＝另一隻的名字、{節}＝節日。

/// 哪一種口吻
enum PetRole: String, CaseIterable, Sendable {
    case kaguya, anya, pochita, iroha, pikachu, reze, anyone

    static func of(_ id: String) -> PetRole {
        if id == "kaguya-2" { return .kaguya }                 // kaguya-shinomiya 是別部作品的輝夜，不能混用
        if id == "iroha" { return .iroha }
        if id == "capvolt" || id.hasPrefix("pikachu") { return .pikachu }
        for r in [PetRole.anya, .pochita, .reze] where id == r.rawValue || id.hasPrefix(r.rawValue + "-") { return r }
        return .anyone
    }
}

struct PetFunLines: Sendable {
    /// 聖誕節、跨年和元旦、農曆年、考前一天、考試當天、考完、其他節日
    var xmas: [String] = []
    var newyear: [String] = []
    var lunar: [String] = []
    var examEve: [String] = []
    var examDay: [String] = []
    var examDone: [String] = []
    var day: [String] = []
    /// 出門回來、躲貓貓（要去躲、被找到、找不到）、追光點、戴上東西、拍照
    var gift: [String] = []
    var hide: [String] = []
    var found: [String] = []
    var hidden: [String] = []
    var laser: [String] = []
    var wear: [String] = []
    var photo: [String] = []

    var all: [String] { xmas + newyear + lunar + examEve + examDay + examDone + day + gift + hide + found + hidden + laser + wear + photo }

    static func of(_ role: PetRole) -> PetFunLines {
        switch role {
        case .kaguya: return kaguya
        case .anya: return anya
        case .pochita: return pochita
        case .iroha: return iroha
        case .pikachu: return pikachu
        case .reze: return reze
        case .anyone: return anyone
        }
    }

    private static let kaguya = PetFunLines(
        xmas: ["聖誕快樂！{我}的願望是，你的願望全部實現！", "地球的聖誕節好漂亮！跟你一起看更漂亮！"],
        newyear: ["新的一年，{我}還要跟你一起！說好了喔！", "三、二、一——新年快樂！今年是你的快樂結局！"],
        lunar: ["新年快樂！紅包拿來——開玩笑的，{我}要你平平安安！", "恭喜發財、金榜題名！{我}練習很久了！"],
        examEve: ["明天就是了……{我}比你還緊張！可是你一定沒問題！", "今天早點睡！{我}幫你把月亮調暗一點。"],
        examDay: ["去吧！把你會的全部寫上去！{我}在這裡等你的快樂結局！", "今天的主角是你！{我}在心裡幫你大聲加油！"],
        examDone: ["辛苦了——！！！考完了！{我}要抱你一百下！", "結束了！不管怎麼樣，你已經是{我}的第一名了！"],
        day: ["今天是{節}！{我}最喜歡熱鬧了！", "{節}快樂！要不要跟{我}一起過？"],
        gift: ["{我}回來了！你看你看，這個給你！", "{我}今天走了好遠！帶了好東西！"],
        hide: ["{我}要躲囉！數到五再找！"],
        found: ["被找到了！你怎麼這麼厲害！", "啊——！{我}的頭髮露出來了嗎！"],
        hidden: ["{我}贏了！{我}在這裡啦！"],
        laser: ["抓到了！……咦，不見了？", "差一點點！再來！"],
        wear: ["好看嗎好看嗎！{我}要戴一整天！"],
        photo: ["拍照！{我}要比耶！"]
    )

    private static let anya = PetFunLines(
        xmas: ["聖誕老公公的心裡說，你很乖。", "聖誕快樂。{我}的襪子很大，裝得下很多花生。"],
        newyear: ["新年快樂！{我}今年也選你當隊友！", "新的一年，新的任務。哇庫哇庫！"],
        lunar: ["恭喜發財。紅包可以換花生嗎？", "新年快樂！{我}穿新衣服了，你看！"],
        examEve: ["明天是大任務。今天要睡飽，這是命令。", "{我}已經知道結果了。是好的。"],
        examDay: ["大任務開始！特務，出發！", "{我}在這裡用念力幫你。嗯——！"],
        examDone: ["任務完成！全部完成！花生派對！", "你最厲害。{我}要把這件事跟全世界說。"],
        day: ["今天是{節}。{我}有調查過。", "{節}快樂！有沒有點心？"],
        gift: ["{我}出任務回來了。這是證物。", "撿到寶物！送你！"],
        hide: ["{我}要潛入了。數到五。"],
        found: ["被發現了。{我}的偽裝很完美才對。", "你會讀心嗎？"],
        hidden: ["{我}在這裡。任務成功！"],
        laser: ["可疑的光點。{我}抓到了。", "手上沒有東西。是幻影！"],
        wear: ["{我}變裝了。沒有人認得出來。"],
        photo: ["{我}要笑得很自然。……呵。"]
    )

    private static let pochita = PetFunLines(
        xmas: ["汪汪！（聖誕快樂！今天一起窩著吧）", "汪～（你就是我的禮物）"],
        newyear: ["汪汪汪！（新年快樂！今年也一起！）"],
        lunar: ["汪！（恭喜恭喜！我要摸頭當紅包）", "汪汪！（新年快樂！平平安安）"],
        examEve: ["汪。（今天早點睡，我幫你守門）", "汪～（你已經準備得很好了）"],
        examDay: ["汪汪！（去吧！我在家等你！）", "汪！（想不出來的時候，想想我）"],
        examDone: ["汪汪汪汪！（你回來了！考完了！）", "汪嗚～（辛苦了，抱抱，睡一整天吧）"],
        day: ["汪！（今天是{節}！）", "汪汪～（{節}快樂！有好吃的嗎？）"],
        gift: ["汪！（我回來了！這個給你）", "汪汪！（我挖到好東西！）"],
        hide: ["汪！（我去躲，你數到五！）"],
        found: ["汪汪！（找到我了！）", "汪～（尾巴露出來了嗎？）"],
        hidden: ["汪！（在這裡啦！等你好久）"],
        laser: ["汪汪汪！（抓到了！……咦？）", "汪！（它又跑了！）"],
        wear: ["汪！（我帥不帥？）"],
        photo: ["汪！（笑一個！）"]
    )

    private static let iroha = PetFunLines(
        xmas: ["聖誕快樂。……今天就稍微放鬆一下，我准了。", "這種日子還在念書，你真的很了不起。"],
        newyear: ["新年快樂。今年的計畫，我陪你一起顧。", "又一年了。……有你在，還不錯。"],
        lunar: ["新年快樂。紅包要存起來，知道嗎？", "過年也可以休息的，不要有罪惡感。"],
        examEve: ["准考證、筆、外套，都收好了嗎？好，去睡。", "現在再念也差不多了。你的實力已經在那裡了。"],
        examDay: ["深呼吸。照平常寫就好，你平常就很強。", "去吧。我……我會一直在這裡等你。"],
        examDone: ["辛苦了。真的，真的辛苦了。", "考完了呢。……可以休息了，這次是真的可以。"],
        day: ["今天是{節}喔。……順便提醒你而已。", "{節}快樂。今天可以吃好一點。"],
        gift: ["我回來了。……順路看到的，給你。", "這個好像適合你。不要誤會，剛好而已。"],
        hide: ["躲貓貓？……好吧，就一次。數到五。"],
        found: ["……這麼快。", "你找東西很快嘛。找課本怎麼沒這麼快？"],
        hidden: ["我在這裡。……你該不會忘記在找我吧？"],
        laser: ["我、我才沒有在追。……剛剛那個不算。", "差一點。再一次。"],
        wear: ["……不會很奇怪吧？", "你喜歡的話，我就戴著。"],
        photo: ["要、要拍了嗎？等一下，瀏海。"]
    )

    private static let pikachu = PetFunLines(
        xmas: ["皮卡皮卡！（聖誕快樂！聖誕樹的電交給我！）", "啾～♪（今天的你也閃閃發亮）"],
        newyear: ["皮～卡～啾！（新年快樂！發射煙火！）"],
        lunar: ["皮卡皮！（恭喜發財！）", "皮卡啾！（新年快樂！大吉大利！）"],
        examEve: ["皮卡。（今天先充飽電）", "皮卡皮。（你已經練到很高等了）"],
        examDay: ["皮卡啾！！（輪到你上場了！）", "皮～卡～！（全力以赴！）"],
        examDone: ["皮卡皮卡啾——！！（通關了！！）", "啾～（辛苦了，體力慢慢補回來）"],
        day: ["皮卡！（今天是{節}！）", "皮卡皮～（{節}快樂！）"],
        gift: ["皮卡！（我回來了！看我找到什麼！）", "皮卡皮卡！（獲得道具！）"],
        hide: ["皮卡！（數到五！）"],
        found: ["皮卡啾！（被找到了！）", "皮～（尾巴太明顯了）"],
        hidden: ["皮卡皮！（我贏了！）"],
        laser: ["皮卡！（抓到了！）", "皮卡？（它也會發電嗎？）"],
        wear: ["皮卡～♪（好看嗎？）"],
        photo: ["皮～卡～啾！（笑一個！）"]
    )

    private static let reze = PetFunLines(
        xmas: ["聖誕快樂。今天可以跟你一起過，我很開心喔。", "外面都是一對一對的呢。……我們也是兩個人呀。"],
        newyear: ["新年快樂。新的一年，也要讓我陪著你喔。", "煙火好漂亮……你也看一下嘛。"],
        lunar: ["新年快樂。紅包就不用了，給我一點時間就好。", "過年耶，要不要一起偷懶一下？"],
        examEve: ["緊張嗎？手給我。……好，沒事了。", "今晚什麼都不要想，想我就好。"],
        examDay: ["去吧，我等你回來。你答應我的喔。", "寫不出來就笑一下，你笑起來運氣會變好。"],
        examDone: ["歡迎回來。我們說好的，去看海吧。", "結束了呢。……現在，時間都是我們的了。"],
        day: ["今天是{節}耶，你記得嗎？", "{節}快樂。要不要約會？"],
        gift: ["我回來囉。有沒有想我？這是禮物。", "路上看到這個，就想到你了。"],
        hide: ["來找我呀。數到五，不可以偷看喔。"],
        found: ["找到我了呢。……我就知道你會來。", "被抓到了。那你要負責喔。"],
        hidden: ["找不到我嗎？我一直都在你旁邊呀。"],
        laser: ["你在逗我玩呀？壞心眼。", "抓到了。……咦，光跑到你手上去了。"],
        wear: ["好看嗎？是為了你戴的喔。"],
        photo: ["靠近一點，不然拍不到我們兩個。"]
    )

    private static let anyone = PetFunLines(
        xmas: ["聖誕快樂！今天也陪著你。"],
        newyear: ["新年快樂！今年也請多多指教！"],
        lunar: ["新年快樂！金榜題名！"],
        examEve: ["明天加油！今天早點睡。", "你已經準備好了。"],
        examDay: ["去吧！你一定可以！"],
        examDone: ["辛苦了！考完了！好好休息！"],
        day: ["今天是{節}！", "{節}快樂！"],
        gift: ["我回來了！帶了這個給你。", "你看我找到什麼！"],
        hide: ["我去躲，數到五再找我！"],
        found: ["被找到了！"],
        hidden: ["我在這裡！我贏了！"],
        laser: ["抓到了！……不見了？", "再來再來！"],
        wear: ["好看嗎？"],
        photo: ["笑一個！"]
    )
}

// MARK: 兩隻的對話

enum PetDuo {
    struct Line: Equatable, Sendable {
        /// 0＝第一隻說、1＝第二隻說
        var who: Int
        var text: String
    }

    /// 這兩隻會聊的（每一段是一來一往幾句）
    static func talks(_ first: PetRole, _ second: PetRole) -> [[Line]] {
        for (key, swap) in [("\(first.rawValue) \(second.rawValue)", false), ("\(second.rawValue) \(first.rawValue)", true)] {
            guard let list = pairs[key] else { continue }
            return list.map { talk in
                talk.split(separator: "|").map { Line(who: ($0.hasPrefix("a:") ? 0 : 1) ^ (swap ? 1 : 0), text: String($0.dropFirst(2))) }
            }
        }
        // 有一隻是自己加的：自己加的那隻開口，另一隻回
        let opener = second == .anyone ? 1 : 0
        let answers = replies[opener == 1 ? first : second] ?? []
        return zip(openers, answers).map { [Line(who: opener, text: $0), Line(who: 1 - opener, text: $1)] }
    }

    static func fill(_ line: String, me: String, other: String) -> String {
        line.replacingOccurrences(of: "{我}", with: me).replacingOccurrences(of: "{你}", with: other)
    }

    private static let openers = ["他今天也很努力耶。", "我們小聲一點，不要吵到他。", "等他考完，我們要去哪裡玩？"]
    private static let replies: [PetRole: [String]] = [
        .kaguya: ["對呀！{我}全部都看到了！", "（超小聲）好——！", "去月亮！不對，先去吃鬆餅！"],
        .anya: ["{我}也很努力。在看他努力。", "噓——。{我}是專業的。", "有花生的地方！"],
        .pochita: ["汪！（對啊！）", "汪。（好）", "汪汪！（有草地的地方！）"],
        .iroha: ["……嗯，是滿努力的。", "你講話就已經吵到了啦。", "先讓他好好睡一覺吧。"],
        .pikachu: ["皮卡！（沒錯！）", "皮。（知道了）", "皮卡皮卡！（去冒險！）"],
        .reze: ["是呀，看著看著就著迷了。", "那我們用眼神聊天？", "去看海吧，我一直想去。"],
        .anyone: ["對啊，真的很棒。", "好，我們安靜陪他。", "哪裡都好，一起去就好！"]
    ]
    private static let pairs: [String: [String]] = [
        "kaguya iroha": [
            "a:{你}{你}！考完我們一起去玩好不好！|b:先讓他把這一頁寫完啦。|a:那{我}先排行程！",
            "b:你今天有沒有乖乖的？|a:有！{我}只吃了一個……兩個鬆餅！|b:……算了，有乖就好。",
            "a:{你}，你以前念書也這麼拚嗎？|b:嗯。所以我知道，現在是最辛苦的時候。|a:那{我}要加倍幫他加油！",
            "b:小聲一點，他在想事情。|a:（超小聲）加——油——！|b:……你這樣也很大聲。"
        ],
        "kaguya anya": [
            "b:{你}是月亮來的嗎？|a:祕密！不過那裡的鬆餅沒有這裡好吃。|b:{我}也有很多祕密。握手。",
            "a:來比賽！誰先讓他笑就贏！|b:{我}會扮鬼臉。看。|a:噗——！{我}先笑了，不算！"
        ],
        "kaguya pochita": [
            "a:{你}好軟喔！{我}可以抱嗎！|b:汪！（可以，抱緊一點）|a:{我}宣布，這裡是地球最棒的地方！",
            "b:汪？（那個圓圓的是什麼？）|a:是鬆餅！分你一半！|b:汪汪汪！（你是好人！）"
        ],
        "kaguya pikachu": [
            "a:{你}真的會放電嗎？{我}想看！|b:皮卡？（你確定？）|a:……{我}站遠一點看！",
            "b:皮卡皮！（來比誰跳得高！）|a:{我}可是從很高很高的地方來的喔！|b:皮卡啾！（那你先跳！）"
        ],
        "kaguya reze": [
            "b:你每天都這麼有精神，不累嗎？|a:不會！有喜歡的人在旁邊就不累！|b:……嗯，我好像懂。",
            "a:{你}在喝什麼？聞起來苦苦的！|b:大人的味道。|a:{我}也要……嗚哇，好苦！"
        ],
        "anya iroha": [
            "a:{你}像老師。|b:我只是比較會排時間而已。|a:請教{我}，怎麼不念書也考一百分。|b:沒有那種方法。",
            "b:花生殼不要放在他的筆記上。|a:{我}在做標記。這裡是重點。|b:……位置還真的是重點。"
        ],
        "anya pochita": [
            "a:狗狗！{我}認識一隻很大的狗狗。|b:汪！（下次介紹給我）|a:約好了。",
            "b:汪。（他在念很難的東西）|a:{我}看懂了。上面寫：該吃點心了。|b:汪汪！（我也這樣覺得！）"
        ],
        "anya pikachu": [
            "a:{你}會放電。是超能力者。|b:皮卡！（你也很特別吧？）|a:……被發現了。",
            "b:皮～卡～……（準備！）|a:不行！這裡有很多紙！|b:皮。（好吧）"
        ],
        "anya reze": [
            "a:{你}的心裡……好複雜。|b:咦？你說什麼呢？|a:沒有。{我}什麼都不知道。",
            "b:小朋友，要不要吃糖？|a:要。可是{我}不會說出祕密。|b:哈哈，我又沒有問。"
        ],
        "pochita iroha": [
            "b:坐好。……手給我。|a:汪！（給你！）|b:……好可愛。不對，要專心。",
            "a:汪嗚……（肚子餓了）|b:等他念完這一輪，再一起吃。|a:汪！（我等得了！）"
        ],
        "pochita pikachu": [
            "a:汪！（你的臉頰紅紅的！）|b:皮卡！（你的頭上有把手！）|a:汪汪！（拉了會發動喔！）",
            "b:皮卡皮卡！（來賽跑！）|a:汪！（跑到他的筆記本那邊！）|b:啾！（不可以踩到字喔）"
        ],
        "pochita reze": [
            "b:你是隻好狗狗呢。|a:汪……（你身上有煙火的味道）|b:鼻子真靈。要幫我保密喔。",
            "a:汪？（你想不想去上學？）|b:……想啊。所以我很喜歡看他念書。|a:汪。（那就一起看）"
        ],
        "iroha pikachu": [
            "b:皮卡！（休息一下嘛！）|a:時間到了才休息。|b:皮卡……（眼睛眨眨）|a:……那就五分鐘。",
            "a:有你在，電費應該很省吧。|b:皮卡！？（重點是那個嗎）|a:生活費很重要的。"
        ],
        "iroha reze": [
            "b:你對他很嚴格耶。|a:因為我覺得他做得到。|b:這句話，要直接跟他說啦。",
            "a:{你}，不要一直逗他。|b:我只是在幫他放鬆呀。|a:……好像真的有效，先不管你。"
        ],
        "pikachu reze": [
            "b:你的電，跟煙火好像喔。|a:皮卡啾！（可是我比較可愛）|b:嗯，這點我同意。",
            "a:皮卡？（要不要一起去看海？）|b:好啊，等他考完，大家一起去。|a:皮卡皮！（約定了！）"
        ]
    ]
}

// MARK: 出門帶回來的東西

struct PetTreasure: Identifiable, Sendable {
    let id: String
    let face: String
    let name: String
    let story: String
    /// 0 常見、1 少見、2 稀有、3 傳說
    let rank: Int

    static let ranks = ["常見", "少見", "稀有", "傳說"]

    /// 離開多久才算出門一趟、一天最多帶幾次
    static let trip = 2400.0
    static let perDay = 3

    /// 各種稀有度的機會：上次出門到現在念了幾小時，越久越容易帶到好東西
    static func odds(hours: Double) -> [Double] {
        let h = min(max(hours, 0), 8)
        return [70 - 5 * h, 23 + 2 * h, 6 + 2 * h, 1 + h]
    }

    /// 帶哪一樣回來。同一種稀有度裡，多半挑還沒有的
    static func pick(owned: Set<String>, hours: Double, roll: () -> Double) -> PetTreasure {
        let odds = odds(hours: hours)
        var r = roll() * odds.reduce(0, +)
        var rank = 0
        while rank < odds.count - 1, r >= odds[rank] {
            r -= odds[rank]
            rank += 1
        }
        let same = all.filter { $0.rank == rank }
        let fresh = same.filter { !owned.contains($0.id) }
        let from = !fresh.isEmpty && roll() < 0.75 ? fresh : same
        return from[min(Int(roll() * Double(from.count)), from.count - 1)]
    }

    static func find(_ id: String) -> PetTreasure? { all.first { $0.id == id } }

    static let all: [PetTreasure] = [
        PetTreasure(id: "shell", face: "🐚", name: "貝殼", story: "放在耳邊聽得到海。也可能只是冷氣的聲音。", rank: 0),
        PetTreasure(id: "leaf", face: "🍁", name: "紅葉", story: "飄下來的時候，剛好掉在頭上。", rank: 0),
        PetTreasure(id: "stone", face: "🪨", name: "圓圓的石頭", story: "滾了很久很久，是摩擦力磨圓的。", rank: 0),
        PetTreasure(id: "feather", face: "🪶", name: "羽毛", story: "在真空裡，它會跟保齡球一起落地。", rank: 0),
        PetTreasure(id: "button", face: "🔘", name: "鈕扣", story: "不知道是誰大衣上的，先幫他保管。", rank: 0),
        PetTreasure(id: "chestnut", face: "🌰", name: "栗子", story: "松鼠看了我一眼，應該是要送我的意思。", rank: 0),
        PetTreasure(id: "daisy", face: "🌼", name: "小雛菊", story: "用花瓣占卜：會考上、會考上、會考上。", rank: 0),
        PetTreasure(id: "cloud", face: "☁️", name: "一小朵雲", story: "裝在罐子裡帶回來的，打開就會不見。", rank: 0),
        PetTreasure(id: "key", face: "🗝️", name: "舊鑰匙", story: "試過了，打不開考古題的答案。", rank: 0),
        PetTreasure(id: "coin", face: "🪙", name: "硬幣", story: "連丟十次都是正面，機率只有 1/1024。", rank: 0),
        PetTreasure(id: "apple", face: "🍎", name: "掉下來的蘋果", story: "樹下有個人看著它發呆，我就先撿走了。", rank: 0),
        PetTreasure(id: "yarn", face: "🧶", name: "毛線球", story: "旁邊好像有一隻貓，又好像沒有。", rank: 0),
        PetTreasure(id: "ticket", face: "🎫", name: "車票", story: "目的地寫著「明年九月的新學校」。", rank: 0),
        PetTreasure(id: "candle", face: "🕯️", name: "蠟燭", story: "小小一盞，可以陪你念到睡前。", rank: 0),
        PetTreasure(id: "jar", face: "🫙", name: "瓶子裡的紙條", story: "上面寫著：「先把那一題算完再說。」", rank: 0),
        PetTreasure(id: "clip", face: "📎", name: "迴紋針", story: "夾得住講義，夾不住時間。", rank: 0),
        PetTreasure(id: "magnet", face: "🧲", name: "磁鐵", story: "切成兩半，還是各有南北極。", rank: 1),
        PetTreasure(id: "hourglass", face: "⏳", name: "沙漏", story: "倒過來一次，剛好寫完一題。", rank: 1),
        PetTreasure(id: "rainbow", face: "🌈", name: "瓶子裡的彩虹", story: "用三稜鏡接來的，七個顏色都在。", rank: 1),
        PetTreasure(id: "compass", face: "🧭", name: "指南針", story: "旁邊有電流的時候，它會轉頭去看。", rank: 1),
        PetTreasure(id: "snow", face: "❄️", name: "不會融化的雪花", story: "六個角，沒有兩片是一樣的。", rank: 1),
        PetTreasure(id: "yoyo", face: "🪀", name: "溜溜球", story: "位能、動能、位能、動能……", rank: 1),
        PetTreasure(id: "die", face: "🎲", name: "命運的骰子", story: "有人說上帝不擲骰子，可是我撿到了。", rank: 1),
        PetTreasure(id: "drum", face: "🥁", name: "邦哥鼓", story: "一位教物理的先生借我的，他打得很好。", rank: 1),
        PetTreasure(id: "postcard", face: "🏞️", name: "明信片", story: "背面寫著：「風景很好，考完一起來。」", rank: 1),
        PetTreasure(id: "lantern", face: "🏮", name: "燈籠", story: "沿路照著回來，一點都不怕黑。", rank: 1),
        PetTreasure(id: "chime", face: "🎐", name: "風鈴", story: "每一聲都是一個共振頻率。", rank: 1),
        PetTreasure(id: "bear", face: "🧸", name: "小熊", story: "在路上遇到的，牠說想看你念書。", rank: 1),
        PetTreasure(id: "star", face: "⭐️", name: "掉下來的星星", story: "還有一點燙，先不要摸。", rank: 2),
        PetTreasure(id: "moon", face: "🌙", name: "月亮的碎片", story: "重力只有六分之一，拿起來輕輕的。", rank: 2),
        PetTreasure(id: "box", face: "📦", name: "關著的箱子", story: "裡面有貓嗎？打開之前都不知道。", rank: 2),
        PetTreasure(id: "photon", face: "💡", name: "一顆光子", story: "跑得好快，抓了好久。不要問它走哪一條縫。", rank: 2),
        PetTreasure(id: "saturn", face: "🪐", name: "土星的一小段環", story: "它說沒關係，還有很多。", rank: 2),
        PetTreasure(id: "meteor", face: "☄️", name: "流星", story: "已經幫你許願了，願望你知道的。", rank: 2),
        PetTreasure(id: "crystal", face: "🔮", name: "水晶球", story: "看到你在榜單上。字有點小，可是是你沒錯。", rank: 2),
        PetTreasure(id: "scroll", face: "📜", name: "遺失的筆記", story: "「我有一個很漂亮的證明，可惜空白的地方太小。」", rank: 2),
        PetTreasure(id: "map", face: "🗺️", name: "宇宙地圖", story: "上面標著：「你在這裡」。", rank: 2),
        PetTreasure(id: "hole", face: "🕳️", name: "口袋黑洞", story: "靠近一點時間會變慢，趕進度的時候很好用。", rank: 3),
        PetTreasure(id: "trophy", face: "🏆", name: "還沒刻名字的獎盃", story: "名字的地方留給你。", rank: 3),
        PetTreasure(id: "rocket", face: "🚀", name: "小火箭", story: "燃料是你念過的每一個小時。", rank: 3),
        PetTreasure(id: "galaxy", face: "🌌", name: "一整條銀河", story: "摺好放在口袋裡帶回來的。", rank: 3),
        PetTreasure(id: "letter", face: "💌", name: "未來的你寄來的信", story: "「謝謝你那時候沒有放棄。」", rank: 3)
    ]
}

// MARK: 節日、考試那幾天

struct PetDays: Equatable, Sendable {
    enum Kind: Sendable { case xmas, newyear, lunar, examEve, examDay, examDone, day }

    let kind: Kind
    let name: String
    /// 冒出來的小圖
    let face: String

    /// 那天是什麼日子；考試的優先。exams 是每一場的日期
    static func of(_ date: Date, exams: [Date] = [], calendar: Calendar = .current) -> PetDays? {
        let today = calendar.startOfDay(for: date)
        let gaps = exams.compactMap { calendar.dateComponents([.day], from: today, to: calendar.startOfDay(for: $0)).day }
        if gaps.contains(0) { return PetDays(kind: .examDay, name: "考試當天", face: "🔥") }
        if gaps.contains(1) { return PetDays(kind: .examEve, name: "考試前一天", face: "🍀") }
        if gaps.contains(-1), !gaps.contains(where: { $0 > 0 }) { return PetDays(kind: .examDone, name: "考完了", face: "🎉") }
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let c = gregorian.dateComponents([.month, .day], from: date)
        let solar: [String: PetDays] = [
            "1/1": PetDays(kind: .newyear, name: "元旦", face: "🎆"), "2/14": PetDays(kind: .day, name: "情人節", face: "💝"),
            "3/14": PetDays(kind: .day, name: "圓周率日", face: "🥧"), "4/1": PetDays(kind: .day, name: "愚人節", face: "🤡"),
            "10/31": PetDays(kind: .day, name: "萬聖節", face: "🎃"), "12/24": PetDays(kind: .xmas, name: "平安夜", face: "🎄"),
            "12/25": PetDays(kind: .xmas, name: "聖誕節", face: "🎄"), "12/31": PetDays(kind: .newyear, name: "跨年", face: "🎆"),
        ]
        // 農曆先看：除夕、春節比國曆的節日重要
        var chinese = Calendar(identifier: .chinese)
        chinese.timeZone = calendar.timeZone
        let l = chinese.dateComponents([.month, .day], from: date)
        if let next = chinese.date(byAdding: .day, value: 1, to: date) {
            let n = chinese.dateComponents([.month, .day], from: next)
            if n.month == 1, n.day == 1, n.isLeapMonth != true { return PetDays(kind: .lunar, name: "除夕", face: "🧧") }
        }
        if l.isLeapMonth != true, let m = l.month, let d = l.day {
            switch (m, d) {
            case (1, 1 ... 3): return PetDays(kind: .lunar, name: d == 1 ? "大年初一" : d == 2 ? "大年初二" : "大年初三", face: "🧧")
            case (1, 15): return PetDays(kind: .day, name: "元宵節", face: "🏮")
            case (5, 5): return PetDays(kind: .day, name: "端午節", face: "🐲")
            case (7, 7): return PetDays(kind: .day, name: "七夕", face: "🎋")
            case (8, 15): return PetDays(kind: .day, name: "中秋節", face: "🌕")
            default: break
            }
        }
        return solar["\(c.month ?? 0)/\(c.day ?? 0)"]
    }
}

// MARK: 寵物日記

/// 那天跟寵物做了什麼、牠寫的日記
struct PetDayNote: Codable, Equatable, Sendable {
    var fed = 0
    var balls = 0
    var petted = 0
    var gifts: [String] = []
    var friend: String?
    /// 寫好的日記、誰寫的
    var text: String?
    var writer: String?

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T { ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
        fed = get(.fed, 0)
        balls = get(.balls, 0)
        petted = get(.petted, 0)
        gifts = get(.gifts, [])
        friend = (try? c.decodeIfPresent(String.self, forKey: .friend)) ?? nil
        text = (try? c.decodeIfPresent(String.self, forKey: .text)) ?? nil
        writer = (try? c.decodeIfPresent(String.self, forKey: .writer)) ?? nil
    }
}

struct PetDiaryLines: Sendable {
    var open: [String] = []
    var long: [String] = []
    var mid: [String] = []
    var short: [String] = []
    var none: [String] = []
    var book: [String] = []
    var goal: [String] = []
    var good: [String] = []
    var soso: [String] = []
    var tired: [String] = []
    var fed: [String] = []
    var ball: [String] = []
    var petted: [String] = []
    var gift: [String] = []
    var friend: [String] = []
    var close: [String] = []

    var all: [String] { open + long + mid + short + none + book + goal + good + soso + tired + fed + ball + petted + gift + friend + close }

    static func of(_ role: PetRole) -> PetDiaryLines {
        switch role {
        case .kaguya: return kaguya
        case .anya: return anya
        case .pochita: return pochita
        case .iroha: return iroha
        case .pikachu: return pikachu
        case .reze: return reze
        case .anyone: return anyone
        }
    }

    private static let kaguya = PetDiaryLines(
        open: ["今天的{我}也很有精神！", "{我}的日記，開始！"],
        long: ["你今天念了{時}！{我}數都數累了，你還在寫。"],
        mid: ["你今天念了{時}。這樣剛剛好，明天還會想念。"],
        short: ["你今天念了{時}。沒關係，月亮也不是每天都圓的。"],
        none: ["你今天沒有念書。{我}在窗邊等了一下下，明天會來吧？"],
        book: ["念最多的是《{本}》，{我}看不懂，可是你看懂了，好帥。"],
        goal: ["而且達成目標了！{我}在心裡放了煙火。"],
        good: ["你說今天很順，{我}也跟著開心起來。"],
        soso: ["你說今天普普通通。普通也很好喔。"],
        tired: ["你說今天很累……{我}想把月亮借你當枕頭。"],
        fed: ["還餵{我}吃了 {次} 次點心，幸福！"],
        ball: ["丟球丟了 {次} 次，{我}都有去追喔！"],
        petted: ["被你摸頭了，嘿嘿。"],
        gift: ["{我}出去玩，帶了{物}回來給你。"],
        friend: ["{友}也在，好熱鬧！"],
        close: ["明天也要一起！", "今天也是快樂結局。晚安！"]
    )

    private static let anya = PetDiaryLines(
        open: ["{我}的觀察報告。", "機密日記，不可以偷看。……可以啦。"],
        long: ["你念了{時}。{我}的腳都坐麻了，你還沒有。"],
        mid: ["你念了{時}。任務順利。"],
        short: ["你念了{時}。短短的，可是有念就是有念。"],
        none: ["今天沒有念書。{我}調查過了，原因是：休息。"],
        book: ["最常出現的是《{本}》。裡面沒有圖畫書好看，{我}不推薦。"],
        goal: ["目標達成。{我}頒發花生勳章。"],
        good: ["你說很順。{我}早就知道了。"],
        soso: ["你說普通。{我}也普通。握手。"],
        tired: ["你說很累。{我}把娃娃借你抱。"],
        fed: ["收到花生 {次} 次。很好。"],
        ball: ["追球 {次} 次。體能訓練完畢。"],
        petted: ["頭被摸了。{我}裝作沒事。"],
        gift: ["出任務帶回{物}。已經交給你。"],
        friend: ["跟{友}一起行動。我們是搭檔。"],
        close: ["報告完畢。", "明天繼續監視。哇庫哇庫。"]
    )

    private static let pochita = PetDiaryLines(
        open: ["（紙上有一個腳印）", "汪。（今天的日記）"],
        long: ["你念了{時}。我趴在旁邊，腳都麻了，可是很開心。"],
        mid: ["你念了{時}。翻書的聲音聽著聽著，我睡著了一下。"],
        short: ["你念了{時}。剩下的時間，希望你有好好休息。"],
        none: ["今天沒有念書。沒關係，你有回來就好。"],
        book: ["你最常翻的是《{本}》，上面都是你的味道。"],
        goal: ["你做到今天的目標了！我的尾巴停不下來。"],
        good: ["你說今天很順，我就轉了三圈。"],
        soso: ["你說今天普通。能普通地過一天，是很棒的事。"],
        tired: ["你說很累。我靠過去一點，讓你暖暖的。"],
        fed: ["吃了 {次} 次吐司，好幸福。"],
        ball: ["撿球 {次} 次！可以一直玩到天黑！"],
        petted: ["你摸了我的頭。今天最好的事。"],
        gift: ["我挖到{物}，叼回來給你了。"],
        friend: ["跟{友}擠在一起，很溫暖。"],
        close: ["汪。（晚安）", "明天我也在這裡。"]
    )

    private static let iroha = PetDiaryLines(
        open: ["……只是順手記一下而已。", "今天的紀錄。"],
        long: ["你念了{時}。……說真的，我滿佩服的。"],
        mid: ["你念了{時}，步調很穩，這樣最好。"],
        short: ["你念了{時}。忙的日子也有，不用一直怪自己。"],
        none: ["今天沒有念。好好休息也是計畫的一部分。"],
        book: ["花最多時間的是《{本}》，辛苦了。"],
        goal: ["目標也達成了，我有打勾。"],
        good: ["你說很順。要記得這種感覺。"],
        soso: ["你說普通。普通的日子累積起來，其實很厲害的。"],
        tired: ["你說很累。……早點睡，這不是建議。"],
        fed: ["你給了我 {次} 次點心。我會記得還你的。"],
        ball: ["陪你丟球 {次} 次。才沒有很開心。"],
        petted: ["你摸我的頭……算了，今天特別准。"],
        gift: ["路上看到{物}，就帶回來給你了。順路而已。"],
        friend: ["{友}也在，有點吵，不過還不錯。"],
        close: ["明天見。", "就寫到這裡。……晚安。"]
    )

    private static let pikachu = PetDiaryLines(
        open: ["皮卡！（今天的冒險紀錄！）"],
        long: ["你念了{時}！經驗值滿到溢出來了！"],
        mid: ["你念了{時}，穩穩升級中！"],
        short: ["你念了{時}。小小的經驗值也是經驗值！"],
        none: ["今天是補體力的一天。"],
        book: ["今天主要挑戰的是《{本}》！"],
        goal: ["目標攻略成功！獎章一個！"],
        good: ["你說很順，我的尾巴都豎起來了！"],
        soso: ["你說普通，那明天我多幫你充一點電！"],
        tired: ["你說很累，我的臉頰借你靠，不會電你的。"],
        fed: ["吃了 {次} 次蘋果，好甜！"],
        ball: ["追球 {次} 次，速度又變快了！"],
        petted: ["被摸臉頰了，啾～"],
        gift: ["在草叢裡找到{物}，送給你！"],
        friend: ["跟{友}組隊，超強的！"],
        close: ["皮卡啾！（明天也要冒險！）", "紀錄完成。晚安！"]
    )

    private static let reze = PetDiaryLines(
        open: ["偷偷寫給你的。", "你應該會看到這個吧？"],
        long: ["你今天念了{時}耶。一直看著書，都不看我。"],
        mid: ["你今天念了{時}。認真的側臉，我看了好久。"],
        short: ["你今天念了{時}。剩下的時間，是不是在想我？"],
        none: ["今天你沒有念書。偶爾這樣也很好，對吧？"],
        book: ["你跟《{本}》在一起最久，我有一點吃醋。"],
        goal: ["說要做到的都做到了，真拿你沒辦法。"],
        good: ["你說今天很順，那我也算順利的一天。"],
        soso: ["你說普通。可是有你的普通，我很喜歡。"],
        tired: ["你說很累。明天見面的時候，讓我抱一下。"],
        fed: ["你請我喝了 {次} 次咖啡，有記得我喜歡呢。"],
        ball: ["陪你丟球 {次} 次，你看起來好開心。"],
        petted: ["你摸了我的頭，我假裝沒有很開心。"],
        gift: ["我帶了{物}給你，要好好收著喔。"],
        friend: ["{友}也在，不過我還是比較想跟你說話。"],
        close: ["晚安。夢裡見。", "明天也要來找我喔。"]
    )

    private static let anyone = PetDiaryLines(
        open: ["今天的日記。"],
        long: ["你念了{時}，好厲害！"],
        mid: ["你念了{時}，做得很好。"],
        short: ["你念了{時}，有往前就好。"],
        none: ["今天沒有念書，好好休息了。"],
        book: ["念最多的是《{本}》。"],
        goal: ["今天的目標達成了！"],
        good: ["你說今天很順，我也很開心。"],
        soso: ["你說今天普通，明天也一起加油。"],
        tired: ["你說今天很累，早點休息喔。"],
        fed: ["吃了 {次} 次點心，好好吃！"],
        ball: ["丟球玩了 {次} 次！"],
        petted: ["被摸頭了，好舒服。"],
        gift: ["我帶了{物}回來送你。"],
        friend: ["{友}也一起玩。"],
        close: ["明天見！"]
    )
}

enum PetDiary {
    /// 照那天真的發生的事寫。同一天、同樣的事每次寫出來都一樣（用日期挑句子）
    static func write(day: String, role: PetRole, me: String, seconds: Double, goal: Bool, mood: Int?, book: String?, note: PetDayNote) -> String {
        let l = PetDiaryLines.of(role)
        var seed = day.unicodeScalars.reduce(UInt64(7)) { $0 &* 31 &+ UInt64($1.value) }
        func one(_ list: [String]) -> String {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return list.isEmpty ? "" : list[Int((seed >> 33) % UInt64(list.count))]
        }
        var out = [one(l.open)]
        out.append(one(seconds < 60 ? l.none : seconds < 3600 ? l.short : seconds < 14400 ? l.mid : l.long))
        if seconds >= 600, book != nil { out.append(one(l.book)) }
        if goal { out.append(one(l.goal)) }
        if let m = mood { out.append(one(m >= 2 ? l.good : m == 1 ? l.soso : l.tired)) }
        var played: [String] = []
        if let g = note.gifts.last { played.append(one(l.gift).replacingOccurrences(of: "{物}", with: "「" + g + "」")) }
        if note.fed > 0 { played.append(one(l.fed).replacingOccurrences(of: "{次}", with: "\(note.fed)")) }
        if note.balls > 0 { played.append(one(l.ball).replacingOccurrences(of: "{次}", with: "\(note.balls)")) }
        if note.petted > 0 { played.append(one(l.petted)) }
        out.append(contentsOf: played.prefix(2))               // 全部都寫會太長
        if let f = note.friend { out.append(one(l.friend).replacingOccurrences(of: "{友}", with: f)) }
        out.append(one(l.close))
        return out.joined().replacingOccurrences(of: "{我}", with: me)
            .replacingOccurrences(of: "{時}", with: " " + StudyText.long(seconds)).replacingOccurrences(of: "{本}", with: book ?? "")
    }
}
