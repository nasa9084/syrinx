"""How numbers are read with what they count: 3本 is さんぼん, 1人 is ひとり"""

DIGITS = ["", "いち", "に", "さん", "よん", "ご", "ろく", "なな", "はち", "きゅう"]
DAYS = {1: "ついたち", 2: "ふつか", 3: "みっか", 4: "よっか", 5: "いつか", 6: "むいか", 7: "なのか", 8: "ようか", 9: "ここのか", 10: "とおか", 14: "じゅうよっか", 20: "はつか", 24: "にじゅうよっか"}

# By how they change: "k", "s" and "t" only make the number end in っ (いっこ), "kg" becomes が after 3 (さんがい), "h" becomes ぱ after 1, 6,
# 8 and 10 and ば after 3 (いっぽん, さんぼん), and "hp" ぱ after 3 and 4 too (さんぷん)
KINDS = {
    "": """
        円:えん 人:にん 年:ねん 月:がつ 日:にち 時:じ 時間:じかん 秒:びょう 枚:まい 台:だい 倍:ばい 度:ど
        番:ばん 番目:ばんめ 位:い 畳:じょう 名:めい 割:わり 代:だい 号:ごう 号室:ごうしつ 段:だん 番線:ばんせん
        行:ぎょう 部:ぶ 問:もん 粒:つぶ 駅:えき 年間:ねんかん 年生:ねんせい 日間:にちかん 人前:にんまえ
        メートル:めーとる センチ:せんち グラム:ぐらむ パーセント:ぱーせんと ページ:ぺーじ リットル:りっとる
    """,
    "hp": """
        分:ふん 分間:ふんかん 泊:はく 発:はつ
    """,
    "s": """
        歳:さい 才:さい 週間:しゅうかん 冊:さつ 世紀:せいき 種類:しゅるい 試合:しあい 社:しゃ 章:しょう
        世帯:せたい 席:せき 隻:せき 食:しょく 周年:しゅうねん
    """,
    "k": """
        回:かい 回目:かいめ 個:こ 曲:きょく 巻:かん カ月:かげつ ヶ月:かげつ か月:かげつ ヵ月:かげつ カ所:かしょ
        ヶ所:かしょ か所:かしょ カ国:かこく 件:けん キロ:きろ
    """,
    "kg": """
        階:かい 軒:けん
    """,
    "t": """
        点:てん 頭:とう 通:つう 着:ちゃく 丁目:ちょうめ
    """,
    "h": """
        本:ほん 匹:ひき 杯:はい 票:ひょう
    """,
}
COUNTERS = {counter: (reading, kind) for kind, pairs in KINDS.items() for counter, reading in (pair.split(":") for pair in pairs.split())}

HALF_VOICED = str.maketrans("はひふへほ", "ぱぴぷぺぽ")
VOICED = str.maketrans("はひふへほかきくけこ", "ばびぶべぼがぎぐげご")

def below_10000(number):
    result = ""
    for unit, name in (1000, "せん"), (100, "ひゃく"), (10, "じゅう"):
        digit, number = divmod(number, unit)
        if digit:
            result += ("" if digit == 1 else DIGITS[digit]) + name
    for usual, changed in ("さんせん", "さんぜん"), ("はちせん", "はっせん"), ("さんひゃく", "さんびゃく"), ("ろくひゃく", "ろっぴゃく"), ("はちひゃく", "はっぴゃく"):
        result = result.replace(usual, changed)
    return result + DIGITS[number]

def read_number(number):
    if number == 0:
        return "ぜろ"
    result = ""
    for unit, name in (10**8, "おく"), (10**4, "まん"):
        digits, number = divmod(number, unit)
        if digits:
            result += below_10000(digits) + name
    return result + below_10000(number)

def read(digits, counter, before, choose):
    """The reading of digits and what they count after the character `before`, or None. `choose` is a random.Random"""
    if counter not in COUNTERS or len(digits) > 9 or len(digits) > 1 and digits[0] == "0":
        return None
    value = int(digits)
    reading, kind = COUNTERS[counter]
    last = value % 10
    if counter in ("日", "日間") and value in DAYS and not (value == 1 and (counter == "日間" or before != "月")):
        return DAYS[value] + ("かん" if counter == "日間" else "")
    if counter == "人" and value in (1, 2):
        return ["ひとり", "ふたり"][value - 1]
    number = read_number(value)
    if last == 4 and counter in ("人", "年", "年間", "年生", "時", "時間", "円", "日", "人前", "月"):
        number = number[:-2] + ("し" if counter == "月" else "よ")
    if last == 7 and (counter in ("月", "時") or counter in ("時間", "人") and choose.random() < 0.4):
        number = number[:-2] + "しち"
    if last == 9 and counter in ("月", "時", "時間"):
        number = number[:-3] + "く"
    first, rest = reading[0], reading[1:]
    if kind and value % 1000:
        if last in (1, 8) or last == 0 and value % 100 or kind[0] in "kh" and (last == 6 or value % 100 == 0):
            number = number[:-1] + "っ"
            if kind[0] == "h":
                first = first.translate(HALF_VOICED)
        elif last == 3 and kind in ("kg", "h"):
            first = first.translate(VOICED)
        elif last in (3, 4) and kind == "hp":
            first = first.translate(HALF_VOICED)
    return number + first + rest
