#include "app.h"

#include <shlobj.h>
#include <shellapi.h>

const string home = "https://github.com/shukuroffalisher-star/sonora-media-player";
Player player;

wstring Item::stem() const {
    wstring n = fileName(wide(path));
    size_t i = n.rfind(L'.');
    return i == wstring::npos || i == 0 ? n : n.substr(0, i);
}
Look currentLook(const Settings &s) {
    bool light = s.mode == 1;
    if (s.mode == 2) {
        DWORD v = 0, n = sizeof v;
        if (!RegGetValueW(HKEY_CURRENT_USER, L"Software\\Microsoft\\Windows\\CurrentVersion\\Themes\\Personalize", L"AppsUseLightTheme", RRF_RT_REG_DWORD, nullptr, &v, &n)) light = v != 0;
    }
    Look l = makeLook(s.kind, light, s.accent);
    l.spectrum = s.spectrum, l.rainbow = s.rainbow;
    return l;
}

// сохранение

static wstring stateFile() { return dataFolder() + L"\\state.json"; }
void Player::load() {
    string text;
    Json j;
    if (!readFile(stateFile(), text)) return;
    if (!Json::parse(text, j)) { // испорченный файл не теряем
        MoveFileExW(stateFile().c_str(), (stateFile() + L".broken").c_str(), MOVEFILE_REPLACE_EXISTING);
        return;
    }
    for (auto &x : j["playlist"].a) {
        Item i;
        i.path = x["path"].text();
        if (i.path.empty()) continue;
        i.title = wide(x["title"].text()), i.artist = wide(x["artist"].text()), i.duration = std::max(0.0, x["duration"].number());
        list.push_back(i);
    }
    volume = (float)std::min(std::max(j["volume"].number(0.8), 0.0), 1.0);
    muted = j["muted"].flag(), shuffle = j["shuffle"].flag(), remaining = j["remaining"].flag();
    repeat = (Repeat)std::min(std::max((int)j["repeat"].number(), 0), 2);
    const Json &e = j["equalizer"];
    eqOn = e["on"].flag();
    auto db = [](const Json &v) { return (float)std::min(std::max(v.number(), -12.0), 12.0); };
    eqPre = db(e["pre"]);
    for (size_t i = 0; i < 10 && i < e["bands"].a.size(); i++) eq[i] = db(e["bands"].a[i]);
    for (auto &p : j["places"].o) places[p.first] = std::max(0.0, p.second.number());
    for (auto &p : j["bookmarks"].o) for (auto &t : p.second.a) marks[p.first].push_back(std::max(0.0, t.number()));
    const Json &s = j["settings"];
    set.kind = (Kind)std::min(std::max((int)s["kind"].number(), 0), 2);
    set.mode = std::min(std::max((int)s["mode"].number(), 0), 2);
    set.accent = std::min(std::max((int)s["accent"].number(-1), -1), 0xffffff);
    set.zoom = (float)std::min(std::max(s["zoom"].number(1), 0.8), 2.0);
    set.spectrum = (Spectrum)std::min(std::max((int)s["spectrum"].number(), 0), 3);
    set.rainbow = s["rainbow"].flag(true), set.hints = s["hints"].flag(true);
    set.step = std::min(std::max(s["step"].number(5), 1.0), 120.0);
    set.resume = s["resume"].flag(true), set.places = s["places"].flag(true), set.autoNext = s["autoNext"].flag(true);
    set.leveling = s["leveling"].flag(), set.hardware = s["hardware"].flag(true), set.onTop = s["onTop"].flag();
    set.updates = s["updates"].flag(true), set.autoFull = s["autoFull"].flag();
    set.soundLanguage = s["soundLanguage"].text(), set.scene = s["scene"].text();
    set.visual = std::min(std::max((int)s["visual"].number(), 0), 5);
    set.dim = (float)std::min(std::max(s["dim"].number(), 0.0), 0.8);
    const Json &w = j["window"];
    if (w["x"].type == Json::Number) mainWindow.left = (int)w["x"].n, mainWindow.top = (int)w["y"].number();
    mainWindow.widthWanted = (float)std::min(std::max(w["width"].number(460), 350.0), 3000.0);
    mainWindow.panelHeight = (float)std::min(std::max(w["panelHeight"].number(260), 160.0), 3000.0);
    int k = (int)w["panel"].number(1);
    mainWindow.panel = k >= 0 && k <= 5 ? (Panel)k : Panel::List;
    if (set.resume) {
        string last = j["last"].text();
        for (size_t i = 0; i < list.size(); i++)
            if (list[i].path == last) { cursor = (int)i; placedAt = std::max(0.0, j["position"].number()); break; }
    }
}
void Player::save(bool at) {
    dirty = true;
    if (!at && now() - savedAt < 1.5) return;
    dirty = false;
    savedAt = now();
    Json j = Json::object(), l = Json::array();
    for (auto &i : list) {
        Json x = Json::object();
        x.set("path", i.path);
        if (!i.title.empty()) x.set("title", utf8(i.title));
        if (!i.artist.empty()) x.set("artist", utf8(i.artist));
        if (i.duration > 0) x.set("duration", i.duration);
        l.a.push_back(x);
    }
    j.set("playlist", l);
    j.set("last", path());
    j.set("position", loaded() ? position() : 0.0);
    j.set("volume", (double)volume), j.set("muted", muted), j.set("shuffle", shuffle), j.set("remaining", remaining), j.set("repeat", (int)repeat);
    Json e = Json::object(), b = Json::array();
    for (float g : eq) b.a.push_back((double)g);
    e.set("on", eqOn), e.set("pre", (double)eqPre), e.set("bands", b);
    j.set("equalizer", e);
    Json pl = Json::object(), bm = Json::object();
    for (auto &p : places) pl.set(p.first, p.second);
    for (auto &p : marks) { Json a = Json::array(); for (double t : p.second) a.a.push_back(t); bm.set(p.first, a); }
    j.set("places", pl), j.set("bookmarks", bm);
    Json s = Json::object();
    s.set("kind", (int)set.kind), s.set("mode", set.mode), s.set("accent", set.accent), s.set("zoom", (double)set.zoom);
    s.set("spectrum", (int)set.spectrum), s.set("rainbow", set.rainbow), s.set("hints", set.hints), s.set("step", set.step);
    s.set("resume", set.resume), s.set("places", set.places), s.set("autoNext", set.autoNext), s.set("leveling", set.leveling);
    s.set("hardware", set.hardware), s.set("onTop", set.onTop), s.set("updates", set.updates), s.set("autoFull", set.autoFull);
    s.set("soundLanguage", set.soundLanguage), s.set("scene", set.scene), s.set("visual", set.visual), s.set("dim", (double)set.dim);
    j.set("settings", s);
    Json w = Json::object();
    w.set("x", mainWindow.left), w.set("y", mainWindow.top), w.set("width", (double)mainWindow.widthWanted);
    w.set("panelHeight", (double)mainWindow.panelHeight), w.set("panel", (int)mainWindow.panel);
    j.set("window", w);
    writeFile(stateFile(), j.dump());
}
void Player::quit() {
    keepPlace();
    save(true);
}

// список

static void collect(const wstring &p, vector<string> &out, int deep = 0) {
    DWORD a = GetFileAttributesW(p.c_str());
    if (a != INVALID_FILE_ATTRIBUTES && a & FILE_ATTRIBUTE_DIRECTORY) {
        if (deep > 12) return;
        WIN32_FIND_DATAW d;
        HANDLE h = FindFirstFileW((p + L"\\*").c_str(), &d);
        if (h == INVALID_HANDLE_VALUE) return;
        vector<wstring> names;
        do {
            wstring n = d.cFileName;
            if (n != L"." && n != L".." && !(d.dwFileAttributes & (FILE_ATTRIBUTE_HIDDEN | FILE_ATTRIBUTE_REPARSE_POINT))) names.push_back(n);
        } while (FindNextFileW(h, &d));
        FindClose(h);
        // «Серия 2» раньше, чем «Серия 10»
        std::sort(names.begin(), names.end(), [](const wstring &x, const wstring &y) {
            return CompareStringW(LOCALE_USER_DEFAULT, NORM_IGNORECASE | 8 /* SORT_DIGITSASNUMBERS, Windows 7 */, x.c_str(), -1, y.c_str(), -1) == CSTR_LESS_THAN;
        });
        for (auto &n : names) collect(p + L"\\" + n, out, deep + 1);
    } else if (deep == 0 || isMediaFile(p)) out.push_back(utf8(p));
}
int Player::add(const vector<string> &paths, bool play) {
    vector<string> all;
    int first = -1;
    for (auto &p : paths) {
        if (isLink(p)) all.push_back(p);
        else if (isPlaylistFile(wide(p))) { int n = (int)list.size(); openPlaylist(wide(p), false); if (first < 0 && (int)list.size() > n) first = n; }
        else collect(wide(p), all);
    }
    for (auto &p : all) {
        int at = -1;
        for (size_t i = 0; i < list.size(); i++) if (list[i].path == p) at = (int)i;
        if (at < 0) {
            at = (int)list.size();
            Item i;
            i.path = p;
            list.push_back(i);
            if (!isLink(p)) toScan.push_back(p);
        }
        if (first < 0) first = at;
    }
    if (first < 0) { if (!paths.empty()) say(L"Здесь нет музыки и видео"); return -1; }
    if (play) start(first);
    else if (current < 0 && cursor < 0) cursor = first, marked = {first};
    scan();
    save();
    mainWindow.repaint();
    return first;
}
/// Узнаёт длину и названия, не мешая играть.
void Player::scan() {
    if (scanning || toScan.empty()) return;
    scanning = true;
    vector<string> part;
    while (!toScan.empty() && part.size() < 20) part.push_back(toScan.front()), toScan.pop_front();
    std::thread([this, part] {
        auto found = std::make_shared<vector<std::pair<string, Meta>>>();
        for (auto &p : part) found->emplace_back(p, probe(wide(p)));
        post([this, found] {
            std::map<string, Meta> by(found->begin(), found->end());
            for (auto &i : list) {
                auto k = by.find(i.path);
                if (k == by.end()) continue;
                i.missing = !k->second.ok;
                if (k->second.ok) i.title = k->second.title, i.artist = k->second.artist, i.duration = k->second.duration;
            }
            scanning = false;
            save();
            mainWindow.repaint();
            scan();
        });
    }).detach();
}
void Player::begin(const vector<string> &open) {
    for (auto &i : list) if (i.duration <= 0 && !isLink(i.path)) toScan.push_back(i.path);
    if (!open.empty()) add(open, true);
    else if (cursor >= 0) {
        marked = {cursor};
        const string &p = list[cursor].path;
        // видео и ссылки сами не выскакивают
        if (!isLink(p) && !isVideoFile(wide(p)) && exists(wide(p))) start(cursor, true, placedAt);
    }
    scan();
}
void Player::remove(std::set<int> which) {
    if (which.empty()) return;
    removed.clear(), removedAt.clear();
    vector<Item> kept;
    int now = -1, at = *which.begin();
    for (int i = 0; i < (int)list.size(); i++) {
        if (which.count(i)) { removed.push_back(list[i]); removedAt.push_back(i); continue; }
        if (i == current) now = (int)kept.size();
        kept.push_back(list[i]);
    }
    bool playingGone = current >= 0 && now < 0;
    list.swap(kept);
    if (playingGone) close();
    current = now;
    cursor = list.empty() ? -1 : std::min(at, (int)list.size() - 1);
    marked.clear();
    if (cursor >= 0) marked = {cursor};
    say(which.size() == 1 ? L"Трек убран. Ctrl+Z вернёт" : L"Убрано треков: " + std::to_wstring(which.size()) + L". Ctrl+Z вернёт");
    save();
    mainWindow.repaint();
}
void Player::undo() {
    if (removed.empty()) return;
    string now = path();
    marked.clear();
    for (size_t i = 0; i < removed.size(); i++) {
        int at = std::min(removedAt[i], (int)list.size());
        list.insert(list.begin() + at, removed[i]);
        marked.insert(at);
    }
    removed.clear(), removedAt.clear();
    if (current >= 0) for (size_t i = 0; i < list.size(); i++) if (list[i].path == now) current = (int)i;
    save();
    mainWindow.repaint();
}
void Player::move(std::set<int> which, int to) {
    vector<Item> out, taken;
    string now = path();
    int at = 0;
    for (int i = 0; i < (int)list.size(); i++) {
        if (i == to) at = (int)out.size();
        if (which.count(i)) taken.push_back(list[i]); else out.push_back(list[i]);
    }
    if (to >= (int)list.size()) at = (int)out.size();
    out.insert(out.begin() + at, taken.begin(), taken.end());
    list.swap(out);
    marked.clear();
    for (size_t i = 0; i < taken.size(); i++) marked.insert(at + (int)i);
    cursor = at;
    if (current >= 0) for (size_t i = 0; i < list.size(); i++) if (list[i].path == now) current = (int)i;
    save();
}
void Player::openPlaylist(const wstring &file, bool play) {
    string raw;
    if (!readFile(file, raw)) return say(L"Список не открылся");
    raw = decodeText(raw);
    size_t cut = file.find_last_of(L"\\/");
    wstring folder = cut == wstring::npos ? L"" : file.substr(0, cut + 1);
    vector<string> found;
    string l;
    raw += '\n';
    for (char c : raw) {
        if (c != '\n' && c != '\r') { l += c; continue; }
        if (ending(file) == L"pls") { size_t e = l.find('='); l = l.compare(0, 4, "File") == 0 && e != string::npos ? l.substr(e + 1) : ""; }
        if (!l.empty() && l[0] != '#') {
            if (isLink(l)) found.push_back(l);
            else {
                wstring w = wide(l);
                if (w.size() > 1 && w[1] != L':' && w[0] != L'\\') w = folder + w;
                if (isMediaFile(w)) found.push_back(utf8(w));
            }
        }
        l.clear();
    }
    if (found.empty()) return say(L"В этом списке нет треков");
    add(found, play);
}
void Player::savePlaylist(const wstring &file) {
    string s = "#EXTM3U\r\n";
    for (auto &i : list) s += "#EXTINF:" + std::to_string((int)i.duration) + "," + utf8(i.name()) + "\r\n" + i.path + "\r\n";
    say(writeFile(file, s) ? L"Список сохранён" : L"Список не сохранился");
}

// воспроизведение

void Player::say(const wstring &s, double seconds) {
    message = s, messageTill = now() + seconds;
    mainWindow.repaint();
    stage.repaint();
}
void Player::keepPlace() {
    if (current < 0 || !loaded() || (deck && deck->state != Deck::Ready)) return;
    double d = duration(), t = position();
    string p = path();
    if (set.places && d > 600 && t > 30 && t < d - 30) places[p] = t; else places.erase(p);
}
/// Закрытие сети и файла может занять миг, поэтому не в главном потоке.
static void retire(std::unique_ptr<Deck> d) {
    if (!d) return;
    d->setVolume(0);
    d->play(false);
    Deck *x = d.release();
    std::thread([x] { delete x; }).detach();
}
void Player::close() {
    *work = true;
    work = std::make_shared<std::atomic<bool>>(false);
    retire(std::move(deck));
    web.reset();
    levels.clear(), cues.clear(), subs.clear();
    subtitle = -2;
    cover = Pixels(), coverId++;
    abFrom = abTo = seeking = -1;
    opened = false;
}
void Player::start(int i, bool paused, double at) {
    if (i < 0 || i >= (int)list.size()) return;
    keepPlace();
    close();
    if (current >= 0 && current < (int)list.size() && current != i) { past.push_back(path()); if (past.size() > 500) past.erase(past.begin()); }
    current = cursor = i;
    marked = {i};
    string p = path();
    auto k = places.find(p);
    if (at < 0) at = set.places && k != places.end() ? k->second : 0;
    if (at > 30 && k != places.end() && !paused) say(L"Продолжаем с " + clockText(at));
    Embed e = embed(p);
    if (e.kind) {
        stage.show(Stage::WebPage);
        web.reset(new Web(stage.h, e, muted ? 0 : volume, at));
    } else {
        DeckOptions o;
        o.paused = paused, o.start = at, o.hardware = set.hardware, o.soundLanguage = set.soundLanguage;
        o.maxWidth = GetSystemMetrics(SM_CXSCREEN), o.maxHeight = GetSystemMetrics(SM_CYSCREEN);
        deck.reset(new Deck(p, o));
        deck->setVolume(muted ? 0 : volume * volume);
        deck->setSpeed(speed);
        applyTone();
    }
    save();
    mainWindow.reveal();
    mainWindow.repaint();
}
void Player::ready() {
    opened = true;
    fails = 0;
    Item &i = list[current];
    i.missing = false;
    if (deck->duration > 0) i.duration = deck->duration;
    if (!deck->title.empty()) i.title = deck->title;
    if (!deck->artist.empty()) i.artist = deck->artist;
    if (!deck->cover.empty()) loadImage(L"", deck->cover, cover);
    wstring file = wide(i.path);
    if (!isLink(i.path) && !cover.w)
        for (const wchar_t *n : {L"cover.jpg", L"folder.jpg", L"cover.png", L"front.jpg"}) {
            wstring f = file.substr(0, file.find_last_of(L"\\/") + 1) + n;
            if (exists(f) && loadImage(f, "", cover)) break;
        }
    coverId++;
    if (deck->video) {
        stage.show(Stage::Video);
        stage.fitVideo();
        if (set.autoFull) stage.setFull(true);
        if (!isLink(i.path)) {
            size_t dot = file.rfind(L'.');
            wstring stem = fileName(file.substr(0, dot)), folder = file.substr(0, file.find_last_of(L"\\/") + 1);
            WIN32_FIND_DATAW d;
            HANDLE h = FindFirstFileW((folder + L"*").c_str(), &d);
            if (h != INVALID_HANDLE_VALUE) {
                do {
                    wstring n = d.cFileName, e = ending(n);
                    if ((e == L"srt" || e == L"ass" || e == L"ssa" || e == L"vtt") && lower(n).compare(0, stem.size(), lower(stem)) == 0) subs.push_back({n, folder + n, -1});
                } while (FindNextFileW(h, &d));
                FindClose(h);
            }
            for (auto &t : deck->subtitles) subs.push_back({t.name, file, t.stream});
            if (!subs.empty()) chooseSubtitle(0);
        }
    } else if (stage.shown && (stage.mode == Stage::Video || stage.mode == Stage::WebPage)) stage.hide();
    if (deck->audio && !isLink(i.path) && deck->duration > 0 && deck->duration < 4 * 3600) {
        auto stop = work;
        std::thread([this, file, stop] {
            auto l = std::make_shared<vector<float>>(levelsOf(file, *stop));
            post([this, l, stop] { if (!*stop) { levels = *l; float top = 0; for (float x : levels) top = std::max(top, x); if (top > 0) for (float &x : levels) x = powf(x / top, 0.8f); rawLevel = leveling(*l); applyTone(); mainWindow.repaint(); } });
        }).detach();
    }
    save();
    mainWindow.repaint();
}
void Player::applyTone() {
    if (!deck) return;
    Tone t;
    t.on = eqOn, t.pre = eqPre;
    memcpy(t.bands, eq, sizeof eq);
    t.level = set.leveling && !levels.empty() ? rawLevel : 0;
    deck->setTone(t);
}
void Player::toggle() {
    if (web) { web->run(web->playing ? "A.pause&&A.pause()" : "A.play&&A.play()"); web->playing = !web->playing; }
    else if (deck) {
        if (deck->ended()) deck->seek(0), deck->play(true);
        else deck->play(!deck->playing());
        keepPlace();
        save();
    } else if (!list.empty()) start(cursor >= 0 && cursor < (int)list.size() ? cursor : 0);
    else chooseFiles(mainWindow.h);
    mainWindow.repaint(), stage.repaint();
}
void Player::stop() {
    if (!loaded()) return;
    keepPlace();
    close();
    if (stage.shown && (stage.mode == Stage::Video || stage.mode == Stage::WebPage)) stage.hide();
    current = -1;
    save();
    mainWindow.repaint();
}
void Player::next(bool manual) {
    if (list.empty()) return;
    auto find = [&](const string &p) { for (size_t i = 0; i < list.size(); i++) if (list[i].path == p) return (int)i; return -1; };
    while (!queue.empty()) {
        int i = find(queue.front());
        queue.erase(queue.begin());
        if (i >= 0) return start(i);
    }
    if (shuffle && list.size() > 1) {
        std::set<string> heard(past.begin(), past.end());
        heard.insert(path());
        vector<int> left;
        for (size_t i = 0; i < list.size(); i++) if (!heard.count(list[i].path)) left.push_back((int)i);
        if (left.empty()) {
            if (repeat == Repeat::Off && !manual) return stop();
            past.clear();
            for (size_t i = 0; i < list.size(); i++) if ((int)i != current) left.push_back((int)i);
        }
        return start(left[(size_t)(now() * 1e6) % left.size()]);
    }
    int i = current + 1;
    if (i >= (int)list.size()) {
        if (repeat == Repeat::Off && !manual) return stop();
        i = 0;
    }
    start(i);
}
void Player::previous() {
    if (list.empty()) return;
    if (loaded() && position() > 4) return seek(0);
    if (shuffle && !past.empty()) {
        string p = past.back();
        past.pop_back();
        for (size_t i = 0; i < list.size(); i++) if (list[i].path == p) { start((int)i); if (!past.empty()) past.pop_back(); return; }
    }
    start(current > 0 ? current - 1 : (int)list.size() - 1);
}
void Player::seek(double t) {
    t = std::max(t, 0.0);
    if (duration() > 0) t = std::min(t, duration());
    if (web) { web->run("A.seek&&A.seek(" + Json(t).dump() + ")"); web->time = t; }
    else if (deck && deck->state == Deck::Ready && !deck->live) deck->seek(t);
    mainWindow.repaint(), stage.repaint();
}
void Player::setVolume(float v) {
    volume = std::min(std::max(v, 0.f), 1.f);
    muted = false;
    if (deck) deck->setVolume(volume * volume);
    if (web) web->run("A.volume&&A.volume(" + Json((double)volume).dump() + ")");
    save();
    mainWindow.repaint(), stage.repaint();
}
void Player::setSpeed(double v) {
    speed = v;
    if (deck) deck->setSpeed(v);
    if (web) web->run("A.speed&&A.speed(" + Json(v).dump() + ")");
    say(v == 1 ? L"Обычная скорость" : L"Скорость " + shortNumber(v) + L"×", 1.5);
}
static const double speeds[] = {0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3};
void Player::stepSpeed(bool up) {
    double best = speed;
    if (up) { for (double s : speeds) if (s > speed + 0.01) { best = s; break; } }
    else for (double s : speeds) if (s < speed - 0.01) best = s;
    setSpeed(best);
}
void Player::pressAB() {
    if (duration() <= 0) return;
    double t = position();
    if (abFrom < 0) abFrom = t, say(L"Начало отрезка " + clockText(t));
    else if (abTo < 0) {
        abTo = t;
        if (abTo < abFrom) std::swap(abFrom, abTo);
        if (abTo - abFrom < 0.5) { abTo = -1; say(L"Отрезок слишком короткий"); } else say(L"Повторяем отрезок " + clockText(abFrom) + L"–" + clockText(abTo));
    } else abFrom = abTo = -1, say(L"Повтор отрезка выключен");
}
void Player::chooseSubtitle(int i) {
    subtitle = subs.empty() ? -2 : i;
    cues.clear();
    if (i < 0 || i >= (int)subs.size()) return;
    Sub s = subs[i];
    auto stop = work;
    std::thread([this, s, stop, i] {
        auto c = std::make_shared<vector<Cue>>(subtitlesOf(s.file, s.stream, *stop));
        post([this, c, stop, i] { if (!*stop && subtitle == i) { cues.swap(*c); stage.repaint(); } });
    }).detach();
}
wstring Player::subtitleText() const {
    if (subtitle < 0) return L"";
    double t = position();
    wstring out;
    for (auto &c : cues) {
        if (c.from > t) break;
        if (t < c.to) out += (out.empty() ? L"" : L"\n") + c.text;
    }
    return out;
}

void Player::tick() {
    double t = now();
    if (!message.empty() && t > messageTill) message.clear(), mainWindow.repaint(), stage.repaint();
    if (deck) {
        if (deck->state == Deck::Failed) {
            wstring why = deck->error, name = list[current].name();
            list[current].missing = true;
            int i = current;
            bool more = set.autoNext && ++fails < (int)list.size() && i + 1 < (int)list.size();
            close();
            current = -1;
            if (more) start(i + 1); 
            say(L"«" + name + L"»: " + why, 6);
        } else if (deck->state == Deck::Ready) {
            if (!opened) ready();
            if (abTo > 0 && deck->position() >= abTo) seek(abFrom);
            if (deck && deck->ended()) {
                places.erase(path());
                if (repeat == Repeat::One) deck->seek(0);
                else if (sleepAfter) sleepAfter = false, stop(), say(L"Доброй ночи");
                else if (set.autoNext) next(false);
                else stop();
            }
        }
    }
    if (web) {
        web->poll();
        if (web->failed) {
            wstring why = web->trouble;
            stop();
            say(why, 8);
        } else {
            Item &i = list[current];
            if (!web->title.empty() && web->title != i.title) i.title = web->title, save();
            if (web->duration > 0) i.duration = web->duration;
            if (web->ended) { web->ended = false; if (repeat == Repeat::One) seek(0), web->run("A.play()"); else if (set.autoNext) next(false); }
        }
    }
    if (sleepAt > 0 && t > sleepAt) { sleepAt = 0; if (playing()) toggle(); say(L"Доброй ночи"); }
    // спектр
    if (t - metered > 0.03) {
        float dt = (float)std::min(t - metered, 0.2);
        metered = t;
        if (deck && playing()) {
            float s[2048], l[kBands];
            deck->samples(s, 2048);
            analyze(s, l);
            meter.update(l, dt);
        } else if (!meter.still()) { meter.update(nullptr, dt); mainWindow.repaint(); }
    }
    if (playing() && t - placedAt > 20) placedAt = t, keepPlace(), dirty = true;
    if (dirty && t - savedAt > 1.5) save(true);
    static bool awake = false;
    bool want = playing() && hasPicture();
    if (want != awake) awake = want, SetThreadExecutionState(ES_CONTINUOUS | (want ? ES_DISPLAY_REQUIRED | ES_SYSTEM_REQUIRED : 0));
}

// меню

vector<MenuItem> Player::speedMenu() {
    vector<MenuItem> m;
    for (double s : speeds) m.push_back({s == 1 ? L"Обычная" : shortNumber(s) + L"×", [this, s] { setSpeed(s); }, fabs(speed - s) < 0.01});
    return m;
}
vector<MenuItem> Player::trackMenu() {
    vector<MenuItem> m;
    if (deck && deck->state == Deck::Ready && deck->audios.size() > 1) {
        MenuItem a{L"Звуковая дорожка"};
        for (size_t i = 0; i < deck->audios.size(); i++)
            a.sub.push_back({deck->audios[i].name, [this, i] { set.soundLanguage = deck->audios[i].lang; deck->setAudio((int)i); save(); }, deck->audioTrack() == (int)i});
        m.push_back(a);
    }
    if (deck && deck->video) {
        MenuItem a{L"Субтитры"};
        a.sub.push_back({L"Выключены", [this] { chooseSubtitle(-1); }, subtitle < 0});
        for (size_t i = 0; i < subs.size(); i++) a.sub.push_back({subs[i].name, [this, i] { chooseSubtitle((int)i); }, subtitle == (int)i});
        m.push_back(a);
    }
    return m;
}
void Player::setSpectrum(Spectrum s) {
    set.spectrum = s;
    if (s == Spectrum::Off) say(L"Спектр убран. Вернуть: кнопка «…», «Показать спектр»", 8);
    save();
    mainWindow.repaint();
}
vector<MenuItem> Player::spectrumMenu() {
    const wchar_t *names[3] = {L"Кубики", L"Столбики", L"Линия"};
    vector<MenuItem> m;
    for (int i = 0; i < 3; i++) m.push_back({names[i], [this, i] { setSpectrum((Spectrum)i); }, (int)set.spectrum == i});
    m.push_back({L"-"});
    m.push_back({L"Убрать спектр", [this] { setSpectrum(Spectrum::Off); }});
    return m;
}
vector<MenuItem> Player::moreMenu(bool all) {
    bool on = duration() > 0;
    vector<MenuItem> m = trackMenu();
    m.push_back({L"Скорость", nullptr, false, true, speedMenu()});
    m.push_back({abFrom < 0 ? L"Начало отрезка A-B" : abTo < 0 ? L"Конец отрезка A-B" : L"Убрать отрезок A-B", [this] { pressAB(); }, false, on});
    m.push_back({L"Поставить закладку", [this] { auto &v = marks[path()]; v.push_back(position()); std::sort(v.begin(), v.end()); say(L"Закладка " + clockText(position())); save(); }, false, on});
    auto k = marks.find(path());
    if (k != marks.end() && !k->second.empty()) {
        MenuItem a{L"Закладки"};
        for (double t : k->second) a.sub.push_back({clockText(t), [this, t] { seek(t); }});
        a.sub.push_back({L"-"});
        a.sub.push_back({L"Удалить все", [this] { marks.erase(path()); save(); mainWindow.repaint(); }});
        m.push_back(a);
    }
    m.push_back({L"-"});
    // на минималистическом виде спектра нет
    if (set.kind != Kind::Minimal) {
        if (set.spectrum == Spectrum::Off) m.push_back({L"Показать спектр", [this] { setSpectrum(Spectrum::Blocks); }});
        else m.push_back({L"Спектр", nullptr, false, true, spectrumMenu()});
    }
    if (all) {
        m.push_back({L"Перемешать", [this] { shuffle = !shuffle; save(); mainWindow.repaint(); }, shuffle});
        MenuItem r{L"Повтор"};
        const wchar_t *names[3] = {L"Выключен", L"Весь список", L"Один трек"};
        for (int i = 0; i < 3; i++) r.sub.push_back({names[i], [this, i] { repeat = (Repeat)i; save(); mainWindow.repaint(); }, (int)repeat == i});
        m.push_back(r);
        m.push_back({L"Стоп", [this] { stop(); }, false, loaded()});
        m.push_back({L"-"});
    }
    MenuItem s{sleepAt > 0 ? L"Таймер сна, осталось " + clockText(sleepAt - now()) : L"Таймер сна"};
    s.sub.push_back({L"Выключен", [this] { sleepAt = 0, sleepAfter = false; }, sleepAt <= 0 && !sleepAfter});
    for (int min : {15, 30, 45, 60, 90}) s.sub.push_back({L"Через " + std::to_wstring(min) + L" минут", [this, min] { sleepAt = now() + min * 60, sleepAfter = false; say(L"Музыка выключится через " + std::to_wstring(min) + L" минут"); }});
    s.sub.push_back({L"После этого трека", [this] { sleepAfter = true, sleepAt = 0; }, sleepAfter});
    m.push_back(s);
    m.push_back({L"Одинаковая громкость", [this] { set.leveling = !set.leveling; applyTone(); save(); }, set.leveling});
    m.push_back({L"-"});
    m.push_back({L"Настройки", [] { mainWindow.open(Panel::Settings); }});
    m.push_back({L"Подсказки и клавиши\tF1", [] { mainWindow.open(Panel::Tips); }});
    return m;
}
