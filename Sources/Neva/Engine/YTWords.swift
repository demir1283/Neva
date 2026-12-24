import Foundation

/// YouTube writes its rows, chips and counts in the app's language (SessionManager's
/// `forceLang`), and some of them can only be told apart by their words. The words of each
/// language, lowercase; Turkish and English always count, the others only when the app is in
/// that language.
enum YTWords {
    enum Topic {
        case listenAgain, community, library, forYou, quickPicks, counts, today, music, releaseKinds, and
        case profiles, podcasts, songs, videos, albums, artists, playlists
    }

    /// Whether `text` says `topic`.
    static func says(_ text: String, _ topic: Topic, in language: AppLanguage = M.language) -> Bool {
        let low = text.lowercased(with: Locale(identifier: "tr_TR"))
        // "I" becomes "ı" in Turkish: the other languages are read their own way too.
        let plain = text.lowercased()
        return words(topic, in: language).contains { low.contains($0) || plain.contains($0) }
    }

    /// The same, for a text that is nothing but the word ("Today").
    static func `is`(_ text: String, _ topic: Topic, in language: AppLanguage = M.language) -> Bool {
        let list = words(topic, in: language)
        return list.contains(text.lowercased(with: Locale(identifier: "tr_TR"))) || list.contains(text.lowercased())
    }

    /// Whether a release's subtitle calls it a single or an EP. In every language: it may
    /// have been kept while the app was in another one.
    static func isSingle(_ subtitle: String) -> Bool {
        subtitle.components(separatedBy: " • ").contains {
            singles.contains($0.trimmingCharacters(in: .whitespaces).lowercased())
        }
    }

    private static let singles: Set<String> = ["single", "ep", "sencillo", "singolo", "сингл", "мини-альбом", "シングル", "싱글"]

    static func words(_ topic: Topic, in language: AppLanguage = M.language) -> [String] {
        let base = both[topic] ?? []
        guard language != .tr, language != .en else { return base }
        return base + (more[language]?[topic] ?? [])
    }

    private static let both: [Topic: [String]] = [
        .listenAgain: ["yeniden dinle", "listen again"],
        .community: ["topluluk", "community"],
        .library: ["kitaplığınızdan", "kitaplığından", "from your library"],
        .forYou: ["tekrar dinle", "sizin için", "senin için", "for you", "derlenen"],
        .quickPicks: ["hızlı seçim", "quick picks"],
        .counts: ["view", "play", "dinlenme", "görüntüleme", "izlenme"],
        .today: ["bugün", "today"],
        .music: ["müzik", "music"],
        .releaseKinds: ["single", "album", "albüm", "ep", "video", "song", "şarkı"],
        .and: [" & ", " ve ", " and "],
        .profiles: ["profil"],
        .podcasts: ["podcast", "bölüm", "episode"],
        .songs: ["şarkı", "song"],
        .videos: ["video"],
        .albums: ["albüm", "album"],
        .artists: ["sanatçı", "artist"],
        .playlists: ["çalma", "playlist", "liste"],
    ]

    private static let more: [AppLanguage: [Topic: [String]]] = [
        .de: [
            .listenAgain: ["noch einmal anhören", "nochmal anhören", "nochmals anhören", "erneut anhören", "wieder anhören"],
            .library: ["mediathek", "bibliothek"], .forYou: ["für dich", "für sie"],
            .quickPicks: ["schnellauswahl", "schnelle auswahl"],
            .counts: ["aufruf", "wiedergabe"], .today: ["heute"], .music: ["musik"],
            .releaseKinds: ["titel", "lied"], .and: [" und "],
            .podcasts: ["folge"], .songs: ["titel", "lieder"], .albums: ["alben"], .artists: ["künstler", "interpret"],
        ],
        .es: [
            .listenAgain: ["volver a escuchar", "vuelve a escuchar", "escuchar de nuevo", "escuchar otra vez"],
            .community: ["comunidad"], .library: ["biblioteca"], .forYou: ["para ti"],
            .quickPicks: ["selección rápida", "selecciones rápidas", "sugerencias rápidas"],
            .counts: ["visualizaci", "vistas", "reproducci"], .today: ["hoy"], .music: ["música"],
            .releaseKinds: ["sencillo", "álbum", "canción", "vídeo"], .and: [" y ", " e "],
            .profiles: ["perfil"], .podcasts: ["pódcast", "episodio"], .songs: ["canci"], .videos: ["vídeo"],
            .albums: ["álbum"], .playlists: ["lista"],
        ],
        .fr: [
            .listenAgain: ["réécouter", "écouter à nouveau", "écoutez à nouveau", "réécoutez"],
            .community: ["communauté"], .library: ["bibliothèque"], .forYou: ["pour vous", "pour toi"],
            .quickPicks: ["sélection rapide", "sélections rapides"],
            .counts: ["vue", "lecture", "écoute"], .today: ["aujourd'hui", "aujourd’hui"], .music: ["musique"],
            .releaseKinds: ["titre", "chanson", "vidéo"], .and: [" et "],
            .podcasts: ["épisode"], .songs: ["titre", "chanson"], .videos: ["vidéo"], .artists: ["artiste"],
        ],
        .it: [
            .listenAgain: ["ascolta di nuovo", "ascolta ancora", "riascolta"],
            .community: ["comunità"], .library: ["raccolta", "libreria"], .forYou: ["per te"],
            .quickPicks: ["scelte rapide", "selezione rapida", "selezioni rapide"],
            .counts: ["visualizzazion", "riproduzion"], .today: ["oggi"], .music: ["musica"],
            .releaseKinds: ["singolo", "brano", "canzone"], .and: [" e "],
            .podcasts: ["episodi", "puntat"], .songs: ["bran", "canzon"], .profiles: ["profil"],
        ],
        .pt: [
            .listenAgain: ["ouvir novamente", "ouvir de novo", "ouça novamente", "ouça de novo"],
            .community: ["comunidade"], .library: ["biblioteca"], .forYou: ["para você"],
            .quickPicks: ["seleções rápidas", "seleção rápida", "escolhas rápidas"],
            .counts: ["visualizaç", "reproduç"], .today: ["hoje"], .music: ["música"],
            .releaseKinds: ["álbum", "música", "vídeo"], .and: [" e "],
            .profiles: ["perfi"], .podcasts: ["episódio"], .songs: ["música", "canç"], .videos: ["vídeo"],
            .albums: ["álbu"],
        ],
        .ru: [
            .listenAgain: ["послушать ещё", "послушать еще", "послушайте ещё", "послушайте еще", "слушать снова", "послушать снова", "послушайте снова"],
            .community: ["сообществ"], .library: ["медиатек", "библиотек", "фонотек"], .forYou: ["для вас", "для тебя"],
            .quickPicks: ["быстрый выбор", "быстрая подборка", "быстрые подборки"],
            .counts: ["просмотр", "прослушиван", "воспроизведен"], .today: ["сегодня"], .music: ["музыка"],
            .releaseKinds: ["сингл", "альбом", "трек", "песня", "композиция", "видео", "мини-альбом"], .and: [" и "],
            .profiles: ["профил"], .podcasts: ["подкаст", "выпуск", "эпизод"], .songs: ["трек", "песн", "композици"],
            .videos: ["видео", "клип"], .albums: ["альбом"], .artists: ["исполнител", "артист"], .playlists: ["плейлист"],
        ],
        .ja: [
            .listenAgain: ["もう一度聴く", "もう一度聞く", "もう一度再生"],
            .community: ["コミュニティ"], .library: ["ライブラリ"], .forYou: ["あなたへの", "あなたのため", "あなたにおすすめ", "さんへの"],
            .quickPicks: ["クイック ピック", "クイックピック", "クイック選曲", "クイック セレクト"],
            .counts: ["再生", "視聴"], .today: ["今日"], .music: ["音楽"],
            .releaseKinds: ["シングル", "アルバム", "曲", "動画"], .and: ["、"],
            .profiles: ["プロフィール"], .podcasts: ["ポッドキャスト", "エピソード"], .songs: ["曲"], .videos: ["動画"],
            .albums: ["アルバム"], .artists: ["アーティスト"], .playlists: ["再生リスト", "プレイリスト"],
        ],
        .ko: [
            .listenAgain: ["다시 듣기", "다시 들어보기"],
            .community: ["커뮤니티"], .library: ["보관함", "라이브러리"], .forYou: ["님을 위한", "나를 위한", "맞춤"],
            .quickPicks: ["빠른 선곡", "빠른 선택", "빠른 추천"],
            .counts: ["조회수", "재생"], .today: ["오늘"], .music: ["음악"],
            .releaseKinds: ["싱글", "앨범", "노래", "동영상"], .and: [" 및 "],
            .profiles: ["프로필"], .podcasts: ["팟캐스트", "에피소드"], .songs: ["노래"], .videos: ["동영상", "비디오"],
            .albums: ["앨범"], .artists: ["아티스트"], .playlists: ["재생목록", "플레이리스트"],
        ],
    ]
}
