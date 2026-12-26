// Ambient mode: сцены и альбомы, фоновые звуки, голос приветствия.
#include "app.h"

#include "../../Sources/CSonora/include/calm.h"
#include <sapi.h>
#include <shlobj.h>

Scenes scenes;
Nature nature;

// сцены

const vector<std::pair<const char *, const wchar_t *>> shelves = {{"art", L"Уютные вечера"}, {"space", L"Космос"}, {"earth", L"Земля с орбиты"}, {"sky", L"Ночное небо"}, {"nature", L"Природа"}, {"", L"Другие сцены"}};
const vector<int> paces = {5, 10, 20, 30, 60, 120, 300, 600, 1800};
wstring paceName(int s) { return s < 60 ? T(L"раз в {1} с", std::to_wstring(s)) : T(L"раз в {1} мин", std::to_wstring(s / 60)); }

static wstring sceneFolder() { return dataFolder() + L"\\Ambient\\"; }
static string sceneBase() {
    char b[500];
    DWORD n = GetEnvironmentVariableA("SONORA_SCENES", b, 500); // для проверки сцен до публикации
    return n > 0 && n < 500 ? b : home + "/releases/download/ambient";
}
/// Другой размер значит, что сцену с тех пор переделали.
static bool here(const Scene::File &f) { return fileSize(sceneFolder() + wide(f.name)) == f.size; }
/// Хватает видео не ниже экрана, иначе самое большое.
static const Scene::File *choose(const vector<Scene::File> &videos) {
    int need = std::min(GetSystemMetrics(SM_CYSCREEN), 1440);
    const Scene::File *best = nullptr;
    for (auto &f : videos) if (!best || (best->height < need ? f.height > best->height : f.height >= need && f.height < best->height)) best = &f;
    return best;
}
wstring Scene::name() const {
    if (wordsLanguage == "ru") return title;
    auto k = names.find(wordsLanguage);
    if (k != names.end()) return k->second;
    const wstring &t = T(title);
    if (t != title) return t;
    k = names.find("en");
    return k == names.end() ? title : k->second;
}
wstring Scene::file() const {
    int best = -1;
    wstring out;
    for (auto &f : videos) if (f.height > best && here(f)) best = f.height, out = sceneFolder() + wide(f.name);
    return out;
}
vector<wstring> Scene::pictures() const {
    vector<wstring> out;
    for (auto &f : photos) { if (!here(f)) return {}; out.push_back(sceneFolder() + wide(f.name)); }
    return out;
}
vector<Scene::File> Scene::missing() const {
    vector<File> out;
    if (album()) { for (auto &f : photos) if (!here(f)) out.push_back(f); }
    else if (const File *f = choose(videos)) { if (!here(*f)) out.push_back(*f); }
    return out;
}
const Scene *Scenes::get(const string &id) const { for (auto &s : list) if (s.id == id) return &s; return nullptr; }
/// Имя пришло из интернета, поэтому только простые буквы: никаких путей.
static bool safeName(const string &n) {
    if (n.empty() || n[0] == '.' || n.size() > 100) return false;
    for (char c : n) if (!((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') || c == '-' || c == '_' || c == '.')) return false;
    return true;
}
bool Scenes::parse(const string &text, vector<Scene> &out) {
    Json j;
    if (!Json::parse(text, j) || j.type != Json::Array) return false;
    auto file = [](const Json &x) { Scene::File f; f.name = x["name"].text(), f.sha = x["sha256"].text(), f.height = (int)x["height"].number(), f.size = x["size"].number(); return f; };
    for (auto &x : j.a) {
        Scene s;
        s.id = x["id"].text(), s.title = wide(x["title"].text()), s.credit = wide(x["credit"].text()), s.group = x["group"].text();
        for (auto &n : x["names"].o) s.names[n.first] = wide(n.second.text());
        bool good = !s.id.empty();
        for (auto &v : x["videos"].a) { s.videos.push_back(file(v)); good = good && safeName(s.videos.back().name); }
        for (auto &v : x["photos"].a) { s.photos.push_back(file(v)); good = good && safeName(s.photos.back().name); }
        if (x["preview"].type == Json::Object) { s.preview = file(x["preview"]); good = good && safeName(s.preview.name); }
        if (good && (!s.videos.empty() || s.album())) out.push_back(s);
    }
    return true;
}
/// Смотрим на диск только когда там что-то могло измениться, а не на каждый кадр.
void Scenes::look() {
    ready.clear();
    for (auto &s : list) if (s.album() ? !s.pictures().empty() : !s.file().empty()) ready.insert(s.id);
}
void Scenes::showPreviews() {
    look();
    for (auto &s : list) {
        Pixels p;
        if (!previews.count(s.id) && !s.preview.name.empty() && here(s.preview) && loadImage(sceneFolder() + wide(s.preview.name), "", p, 480)) previews[s.id] = p, version++;
    }
    mainWindow.repaint();
}
/// Картинки к своим видео и фотографиям, в стороне от окна.
void Scenes::ownPreviews() {
    auto want = std::make_shared<vector<std::pair<string, wstring>>>();
    for (auto &f : myVideos()) if (asked2.insert(ownMark + utf8(f)).second) want->emplace_back(ownMark + utf8(f), f);
    auto &p = myPhotos();
    if (!p.empty() && asked2.insert(utf8(p[0])).second) want->emplace_back(ownPhotos, p[0]);
    if (want->empty()) return;
    std::thread([this, want] {
        CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
        for (auto &w : *want) {
            auto px = std::make_shared<Pixels>();
            if (w.first == ownPhotos ? loadImage(w.second, "", *px, 480) : videoPicture(w.second, *px)) { string id = w.first; post([this, id, px] { previews[id] = *px, version++; mainWindow.repaint(); }); }
        }
        CoUninitialize();
    }).detach();
}
void Scenes::refresh(bool again) {
    if (asking || (asked && !again)) return;
    asked = asking = true;
    error.clear();
    // прежние нарисованные сцены убраны, места на диске они не занимают
    for (const wchar_t *id : {L"river", L"fireplace", L"blackhole", L"aurora", L"snow", L"fireflies", L"candle", L"campfire", L"milkyway", L"moon", L"rain", L"sea", L"stars"})
        for (const wchar_t *end : {L"-1080.mp4", L"-2160.mp4", L".flac", L".jpg"}) DeleteFileW((sceneFolder() + id + end).c_str());
    string text;
    if (list.empty() && readFile(sceneFolder() + L"scenes.json", text)) parse(text, list);
    showPreviews();
    std::thread([this] {
        string t;
        int code = httpGet(sceneBase() + "/scenes.json", [&](const char *d, size_t n) { t.append(d, n); return t.size() < (4u << 20); });
        auto fresh = std::make_shared<vector<Scene>>();
        bool ok = code == 200 && parse(t, *fresh);
        if (ok) { SHCreateDirectoryExW(nullptr, (dataFolder() + L"\\Ambient").c_str(), nullptr); writeFile(sceneFolder() + L"scenes.json", t); }
        post([this, ok, fresh] {
            asking = false;
            if (ok) list = *fresh, showPreviews(); else if (list.empty()) error = T(L"список сцен не загрузился, проверьте интернет");
            mainWindow.repaint();
        });
        if (ok) for (auto &s : *fresh) {
            if (s.preview.name.empty() || here(s.preview)) continue;
            if (fetchFile(sceneBase() + "/" + s.preview.name, sceneFolder() + wide(s.preview.name), s.preview.size, s.preview.sha, nullptr, nullptr).empty()) post([this] { showPreviews(); });
        }
    }).detach();
}
void Scenes::download(const string &id) {
    const Scene *s = get(id);
    if (!loading.empty() || !s) { if (s) player.say(T(L"Сначала докачается другая сцена")); return; }
    vector<Scene::File> files = s->missing();
    double all = 0;
    for (auto &f : files) all += f.size;
    loading = id, part = 0, error.clear();
    *stopIt = false;
    auto stop = stopIt;
    std::thread([this, files, all, id, stop] {
        wstring trouble;
        double got = 0;
        for (auto &f : files) {
            trouble = fetchFile(sceneBase() + "/" + f.name, sceneFolder() + wide(f.name), f.size, f.sha, [this, got, all, f](double p) { double q = (got + p * f.size) / std::max(all, 1.0); post([this, q] { part = q; mainWindow.repaint(); }); }, stop.get());
            if (!trouble.empty()) break;
            got += f.size;
        }
        post([this, trouble, id] {
            loading.clear();
            look();
            if (trouble.empty()) { player.set.scene = id; player.save(); stage.show(Stage::Ambient); stage.playScene(); }
            else if (trouble != L"отмена") error = trouble;
            mainWindow.repaint();
        });
    }).detach();
}
void Scenes::remove(const string &id) {
    if (const Scene *s = get(id)) {
        for (auto &f : s->videos) DeleteFileW((sceneFolder() + wide(f.name)).c_str());
        for (auto &f : s->photos) DeleteFileW((sceneFolder() + wide(f.name)).c_str());
    }
    look();
    mainWindow.repaint();
}
vector<wstring> myVideos() {
    vector<wstring> out;
    for (auto &f : player.set.videos) if (exists(wide(f))) out.push_back(wide(f));
    return out;
}
const vector<wstring> &myPhotos(bool fresh) {
    static vector<wstring> all;
    static double read = -100;
    if (!fresh && now() - read < 5) return all;
    read = now();
    vector<string> found;
    for (auto &p : player.set.photos) if (exists(wide(p))) collect(wide(p), found, isPhotoFile);
    if (found.size() > 5000) found.resize(5000);
    all.clear();
    std::set<string> seen;
    for (auto &f : found) if (seen.insert(f).second) all.push_back(wide(f));
    return all;
}

// фоновые звуки

const vector<const wchar_t *> natureNames = {
    L"Дождь", L"Прибой", L"Ветер", L"Огонь", L"Мягкий шум", L"Тихая музыка", L"Поющая чаша", L"Ритм для наушников", L"Далёкая гроза", L"Ручей", L"Листва", L"Сверчки", L"Капли в пещере",
    L"Глубокий космос", L"Гул корабля", L"Солнечный ветер", L"Звёздная пыль", L"Пульсар", L"Голоса планет", L"Хор", L"Колокольчики", L"Белый шум", L"Вентилятор", L"Салон самолёта", L"Ночной поезд", L"Поющий лёд"};
const vector<std::pair<const wchar_t *, vector<int>>> natureGroups = {
    {L"Космос", {13, 18, 25, 16, 15, 14, 17}}, {L"Природа", {0, 8, 1, 9, 2, 10, 11, 3, 12}}, {L"Музыка", {5, 19, 6, 20, 7}}, {L"Ровные шумы", {4, 21, 22, 23, 24}}};
static MixSet mixSet(const wchar_t *name, std::map<int, double> v, double beat) {
    MixSet s{name, Mix()};
    for (int i = 0; i < CALM_COUNT; i++) s.mix.volumes[i] = v.count(i) ? v[i] : 0;
    s.mix.beat = beat;
    return s;
}
const vector<MixSet> natureSets = {
    mixSet(L"Сон", {{13, .55}, {5, .6}, {0, .35}}, 2.5), mixSet(L"Медитация", {{5, .6}, {6, .55}, {13, .4}, {1, .35}}, 6), mixSet(L"Отдых", {{5, .6}, {3, .55}, {2, .35}}, 10),
    mixSet(L"Фокус", {{0, .45}, {13, .45}, {7, .3}}, 16), mixSet(L"Открытый космос", {{13, .75}, {18, .5}, {25, .4}, {16, .35}}, 6), mixSet(L"Орбитальная станция", {{14, .5}, {13, .55}, {18, .35}}, 10),
    mixSet(L"Туманность", {{13, .6}, {19, .55}, {25, .45}, {5, .4}}, 6), mixSet(L"Гроза за окном", {{0, .6}, {8, .6}, {5, .35}}, 2.5), mixSet(L"Летняя ночь", {{11, .4}, {9, .4}, {10, .3}, {5, .4}}, 6),
    mixSet(L"Ночной берег", {{1, .65}, {13, .4}, {5, .35}}, 2.5), mixSet(L"Храм", {{19, .6}, {6, .55}, {13, .35}}, 6), mixSet(L"Ночной экспресс", {{24, .5}, {5, .5}, {0, .25}}, 2.5),
    mixSet(L"Перелёт", {{23, .45}, {13, .5}, {5, .3}}, 16)};

Mix::Mix() : volumes(CALM_COUNT, 0.0) { volumes[13] = 0.55, volumes[5] = 0.6, volumes[0] = 0.35; }
void Mix::read(const Json &j) {
    if (j.type != Json::Object) return;
    auto hold = [](double x, double a, double b) { return std::min(std::max(x, a), b); };
    const Json &v = j["volumes"], &s = j["shape"];
    if (!v.a.empty()) for (int i = 0; i < CALM_COUNT; i++) volumes[i] = i < (int)v.a.size() ? hold(v.a[i].number(), 0, 1) : 0;
    volume = hold(j["volume"].number(0.6), 0, 1), beat = hold(j["beat"].number(2.5), 0.5, 40), tone = hold(j["tone"].number(432), 60, 2000);
    if (s.a.size() == 4) for (int i = 0; i < 4; i++) shape[i] = hold(s.a[i].number(), 0, 1);
}
Json Mix::json() const {
    Json j = Json::object(), v = Json::array(), s = Json::array();
    for (double x : volumes) v.a.push_back(x);
    for (double x : shape) s.a.push_back(x);
    j.set("volumes", v), j.set("volume", volume), j.set("beat", beat), j.set("tone", tone), j.set("shape", s);
    return j;
}
/// Настоящая запись из папки Sounds рядом с программой. Читается, когда звук понадобился, и остаётся в памяти.
bool Nature::loading(int i) {
    static const std::map<int, const wchar_t *> files = {{0, L"rain"}, {1, L"sea"}, {2, L"wind"}, {3, L"fire"}, {8, L"thunder"}, {9, L"stream"}, {10, L"leaves"}, {11, L"crickets"}, {18, L"saturn"}, {25, L"ice"}};
    static std::set<int> asked, waiting; // только из главного потока
    auto f = files.find(i);
    if (f == files.end()) return false;
    if (asked.insert(i).second) {
        wchar_t me[4096] = L"";
        GetModuleFileNameW(nullptr, me, 4096);
        wstring path = me;
        path = path.substr(0, path.find_last_of(L'\\')) + L"\\Sounds\\" + f->second + L".m4a";
        if (!exists(path)) return false;
        waiting.insert(i);
        std::thread([this, i, path] {
            auto *pcm = new vector<short>(recordOf(path)); // живёт столько же, сколько программа
            post([this, i, pcm] {
                if (!pcm->empty()) calm_record(calm, i, pcm->data(), (int)(pcm->size() / 2));
                waiting.erase(i);
                apply();
            });
        }).detach();
    }
    return waiting.count(i) > 0;
}
void Nature::apply() {
    if (!calm) return;
    // пока запись читается, звук молчит, а не подменяется рассчитанным
    for (int i = 0; i < CALM_COUNT; i++) calm_volume(calm, i, on && mix.volumes[i] > 0 && !loading(i) ? (float)mix.volumes[i] : 0);
    float v = player.muted ? 0 : player.volume;
    calm_master(calm, (float)mix.volume * v * v);
    calm_beat(calm, (float)mix.beat), calm_tone(calm, (float)mix.tone);
    calm_shape(calm, (float)mix.shape[0], (float)mix.shape[1], (float)mix.shape[2], (float)mix.shape[3]);
}
void Nature::set(bool x) {
    if (x == on) return apply();
    on = want = x;
    if (on && !calm && (calm = calm_new(GetTickCount() | 1))) {
        std::thread([this] {
            Out out(false);
            float b[2 * 960];
            double quiet = 0, at = 0;
            bool runs = false;
            for (;;) {
                if (want) quiet = now() + 4; // затихает плавно, потом звуковая карта отдыхает
                bool go = now() < quiet;
                if (go != runs) runs = go, out.pause(!go);
                if (!go) { Sleep(50); continue; }
                calm_render(calm, b, 960);
                out.write(b, 960, at, 1, [] { return false; });
                at += 0.02;
            }
        }).detach();
    }
    apply();
    mainWindow.repaint();
}
void Nature::surprise() { // основа и один-три звука сверху
    static unsigned seed = GetTickCount();
    auto any = [](double a, double b) { seed = seed * 1664525u + 1013904223u; return a + (b - a) * (seed >> 8) / 16777216.0; };
    const int base[] = {0, 1, 4, 9, 13, 14, 15, 24}, top[] = {2, 5, 6, 8, 10, 11, 12, 16, 18, 19, 20, 25};
    std::fill(mix.volumes.begin(), mix.volumes.end(), 0);
    mix.volumes[base[(int)any(0, 8)]] = any(0.5, 0.75);
    for (int i = 0, n = (int)any(1, 4); i < n; i++) mix.volumes[top[(int)any(0, 12)]] = any(0.25, 0.55);
    set(true);
}
int Nature::chosen() const {
    for (size_t i = 0; i < natureSets.size(); i++) if (natureSets[i].mix.volumes == mix.volumes && natureSets[i].mix.beat == mix.beat) return (int)i;
    for (size_t i = 0; i < own.size(); i++) if (own[i].volumes == mix.volumes && own[i].beat == mix.beat) return (int)(natureSets.size() + i);
    return -1;
}

// голос приветствия

/// Большой зал: четыре линии задержки на ухо и два размывающих фильтра.
struct Hall {
    vector<float> comb[2][4], all[2][2];
    size_t c[2][4] = {}, a[2][2] = {};
    float low[2][4] = {};
    Hall() {
        const int n[4] = {2473, 2767, 3217, 3557}, k[2] = {1051, 337};
        for (int e = 0; e < 2; e++) {
            for (int i = 0; i < 4; i++) comb[e][i].assign(n[i] + e * 53, 0.f);
            for (int i = 0; i < 2; i++) all[e][i].assign(k[i] + e * 23, 0.f);
        }
    }
    float run(int e, float x) {
        float out = 0;
        for (int i = 0; i < 4; i++) {
            float &s = comb[e][i][c[e][i]], y = s;
            low[e][i] += (y - low[e][i]) * 0.45f;
            s = x + low[e][i] * 0.88f;
            c[e][i] = (c[e][i] + 1) % comb[e][i].size();
            out += y * 0.25f;
        }
        for (int i = 0; i < 2; i++) {
            float &s = all[e][i][a[e][i]], y = s - out * 0.6f;
            s = out + y * 0.6f;
            a[e][i] = (a[e][i] + 1) % all[e][i].size();
            out = y;
        }
        return out;
    }
};
static std::shared_ptr<std::atomic<bool>> voiceStop = std::make_shared<std::atomic<bool>>(false);
void greetHush() { *voiceStop = true; }

/// Фраза в отсчёты: 22 кГц, моно.
static vector<short> spoken(const wstring &words) {
    vector<short> out;
    ISpVoice *v = nullptr;
    ISpStream *s = nullptr;
    IStream *mem = nullptr;
    ISpObjectTokenCategory *cat = nullptr;
    IEnumSpObjectTokens *list = nullptr;
    ISpObjectToken *who = nullptr;
    const GUID wave = {0xC31ADBAE, 0x527F, 0x4FF5, {0xA2, 0x30, 0xF6, 0x2B, 0xB6, 0x1F, 0xF7, 0x0C}};
    WAVEFORMATEX f = {WAVE_FORMAT_PCM, 1, 22050, 44100, 2, 16, 0};
    if (SUCCEEDED(CoCreateInstance(__uuidof(SpObjectTokenCategory), nullptr, CLSCTX_ALL, __uuidof(ISpObjectTokenCategory), (void **)&cat)) && SUCCEEDED(cat->SetId(SPCAT_VOICES, FALSE)) &&
        SUCCEEDED(cat->EnumTokens(L"Language=409", L"Gender=Female", &list)) && list->Next(1, &who, nullptr) == S_OK &&
        SUCCEEDED(CoCreateInstance(__uuidof(SpVoice), nullptr, CLSCTX_ALL, __uuidof(ISpVoice), (void **)&v)) && SUCCEEDED(v->SetVoice(who)) &&
        SUCCEEDED(CreateStreamOnHGlobal(nullptr, TRUE, &mem)) && SUCCEEDED(CoCreateInstance(__uuidof(SpStream), nullptr, CLSCTX_ALL, __uuidof(ISpStream), (void **)&s)) &&
        SUCCEEDED(s->SetBaseStream(mem, wave, &f)) && SUCCEEDED(v->SetOutput(s, FALSE)) && SUCCEEDED(v->Speak(words.c_str(), SPF_IS_XML, nullptr))) {
        STATSTG t = {};
        HGLOBAL g = nullptr;
        if (SUCCEEDED(mem->Stat(&t, STATFLAG_NONAME)) && SUCCEEDED(GetHGlobalFromStream(mem, &g)) && g) {
            const short *p = (const short *)GlobalLock(g);
            if (p) out.assign(p, p + t.cbSize.QuadPart / 2);
            GlobalUnlock(g);
        }
    }
    for (IUnknown *u : {(IUnknown *)s, (IUnknown *)mem, (IUnknown *)v, (IUnknown *)who, (IUnknown *)list, (IUnknown *)cat}) if (u) u->Release();
    return out;
}
void greetVoice(int hour, float volume) {
    greetHush();
    auto stop = voiceStop = std::make_shared<std::atomic<bool>>(false);
    bool pad = !player.playing() && !nature.on; // тихая подложка, если больше ничего не играет
    std::thread([=] {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        wstring hello = hour >= 5 && hour < 12 ? L"Good morning." : hour >= 12 && hour < 18 ? L"Good afternoon." : L"Good evening.";
        vector<short> v = spoken(L"<rate absspeed=\"-4\"/><pitch absmiddle=\"-4\"/>" + hello + L"<silence msec=\"1400\"/>This is Ambient Mode, in Sonora Media Player.<silence msec=\"1500\"/>"
            L"For the next few hours, you will be here, with us.<silence msec=\"1500\"/>Relax.<silence msec=\"1000\"/>Breathe slowly.<silence msec=\"1200\"/>"
            L"Tune in, to your work. To meditation. To a quiet evening. Or to sleep.<silence msec=\"1500\"/>Let everything else, wait outside.<silence msec=\"1400\"/>And enjoy.");
        CoUninitialize();
        if (v.empty() || *stop) return;
        struct Calm *c = pad ? calm_new(GetTickCount() | 1) : nullptr;
        if (c) { calm_volume(c, CALM_SPACE, 0.5f), calm_volume(c, CALM_CHOIR, 0.6f), calm_volume(c, CALM_MUSIC, 0.4f); calm_master(c, volume * 0.5f); }
        Hall hall;
        Out out(false);
        out.pause(false);
        const double step = 22050 * 0.96 / kRate, tail = 7; // чуть медленнее и ниже
        double n = v.size() / step + tail * kRate, fade = 1;
        float b[2 * 960];
        for (double at = 0; at < n && fade > 0; at += 960) {
            if (c) calm_render(c, b, 960); else memset(b, 0, sizeof b);
            for (int i = 0; i < 960; i++) {
                double q = (at + i) * step;
                size_t k = (size_t)q;
                float x = k + 1 < v.size() ? (v[k] + (v[k + 1] - v[k]) * (float)(q - k)) / 32768.f : 0;
                if (*stop) fade = std::max(fade - 1 / (0.6 * kRate), 0.0);
                float end = (float)(std::min((n - at - i) / (tail * kRate), 1.0) * fade);
                for (int e = 0; e < 2; e++) b[2 * i + e] = (b[2 * i + e] + (x * 0.62f + hall.run(e, x) * 0.5f) * volume) * end;
            }
            out.write(b, 960, at / kRate, 1, [] { return false; });
        }
        out.finish();
        Sleep(200);
        if (c) calm_free(c);
    }).detach();
}
