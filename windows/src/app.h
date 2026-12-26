// Плеер и окна.
#pragma once
#include "deck.h"
#include "paint.h"

#ifndef VERSION
#define VERSION "0.0.0"
#endif
extern const string home; // страница проекта

struct MenuItem {
    wstring text;
    std::function<void()> act;
    bool on = false, enabled = true;
    vector<MenuItem> sub;
};
void popup(HWND w, const vector<MenuItem> &items);
/// Выполнить в главном потоке.
void post(std::function<void()> f);
void openPage(const string &url);

enum class Repeat { Off, All, One };
struct Item {
    string path;
    wstring title, artist;
    double duration = 0;
    bool missing = false;
    wstring name() const { return !title.empty() ? title : isLink(path) ? linkTitle(path) : stem(); }
    wstring stem() const;
};
struct Settings {
    Kind kind = Kind::Classic;
    int mode = 0; // тёмный, светлый, как в Windows
    int accent = -1;
    float zoom = 1;
    Spectrum spectrum = Spectrum::Blocks;
    bool rainbow = true, hints = true;
    double step = 5;
    bool resume = true, places = true, autoNext = true, leveling = false, hardware = true, onTop = false, updates = true, autoFull = false;
    string soundLanguage, scene, language;
    // Ambient mode
    bool greeting = true, greetingVoice = true;
    double photoPace = 20; // секунд на снимок
    vector<string> videos, photos; // свои файлы, у фото ещё и папки
    int visual = 0;
    float dim = 0;
};
Look currentLook(const Settings &s);

/// Страница YouTube и других сервисов внутри окна.
class Web {
public:
    Web(HWND parent, const Embed &e, double volume, double resume);
    ~Web();
    void run(const string &js);
    void resize();
    // что происходит на странице
    bool known = true, playing = false, ended = false, live = false, failed = false;
    double time = 0, duration = 0, asked = 0;
    wstring title, trouble;
    void poll();
    struct Impl;
private:
    std::shared_ptr<Impl> impl;
};

class Player {
public:
    Settings set;
    vector<Item> list;
    int current = -1;
    std::set<int> marked;
    int cursor = -1;
    vector<string> queue; // «играть следующим»
    float volume = 0.8f;
    bool muted = false, shuffle = false, remaining = false;
    Repeat repeat = Repeat::Off;
    bool eqOn = false;
    float eqPre = 0, eq[10] = {};
    double speed = 1;
    std::map<string, double> places;
    std::map<string, vector<double>> marks;

    std::unique_ptr<Deck> deck;
    std::unique_ptr<Web> web;
    vector<float> levels;
    vector<Cue> cues;
    int subtitle = -2; // -2 нет, -1 выключены, дальше номер в `subs`
    struct Sub { wstring name, file; int stream; };
    vector<Sub> subs;
    Pixels cover;
    int coverId = 0;
    wstring message;
    double messageTill = 0;
    double abFrom = -1, abTo = -1;
    double sleepAt = 0;
    bool sleepAfter = false;
    double seeking = -1;
    Meter meter;

    void load();
    void save(bool now = false);
    void begin(const vector<string> &open);
    void tick();
    void quit();

    int add(const vector<string> &paths, bool play);
    void start(int i, bool paused = false, double at = -1);
    void toggle();
    void stop();
    void next(bool manual);
    void previous();
    void seek(double t);
    void jump(double by) { seek(position() + by); }
    void setVolume(float v);
    void setSpeed(double v);
    void stepSpeed(bool up);
    void applyTone();
    void remove(std::set<int> which);
    void undo();
    void move(std::set<int> which, int to);
    void pressAB();
    void chooseSubtitle(int i);
    void say(const wstring &s, double seconds = 3);
    void openPlaylist(const wstring &file, bool play);
    void savePlaylist(const wstring &file);

    bool loaded() const { return deck || web; }
    bool playing() const { return web ? web->playing : deck && deck->playing() && !deck->ended(); }
    bool busy() const { return deck && deck->state == Deck::Opening; }
    double position() const { return web ? web->time : deck ? deck->position() : 0; }
    double duration() const { return web ? web->duration : deck && deck->state == Deck::Ready ? deck->duration : 0; }
    bool hasPicture() const { return web || (deck && deck->state == Deck::Ready && deck->video); }
    string path() const { return current >= 0 && current < (int)list.size() ? list[current].path : ""; }
    wstring subtitleText() const;
    vector<MenuItem> moreMenu(bool all);
    vector<MenuItem> spectrumMenu();
    void setSpectrum(Spectrum s);
    vector<MenuItem> speedMenu();
    vector<MenuItem> trackMenu();

private:
    bool opened = false, dirty = false;
    double savedAt = 0, metered = 0, placedAt = 0;
    int fails = 0;
    float rawLevel = 0;
    vector<string> past;
    vector<Item> removed;
    vector<int> removedAt;
    std::shared_ptr<std::atomic<bool>> work = std::make_shared<std::atomic<bool>>(false);
    void close();
    void keepPlace();
    void ready();
    void scan();
    bool scanning = false;
    std::deque<string> toScan;
};
extern Player player;

/// Фоновые звуки: дождь, прибой, космос. Считаются на ходу и играют рядом с музыкой.
struct Mix {
    vector<double> volumes; // по порядку `natureNames`
    double volume = 0.6, beat = 2.5, tone = 432, shape[4] = {0.5, 0.5, 0.5, 0};
    Mix();
    void read(const Json &j);
    Json json() const;
};
struct MixSet { const wchar_t *name; Mix mix; };
extern const vector<const wchar_t *> natureNames;
extern const vector<std::pair<const wchar_t *, vector<int>>> natureGroups;
extern const vector<MixSet> natureSets;
class Nature {
public:
    Mix mix;
    vector<Mix> own;
    bool on = false;
    void set(bool on);
    /// Отдать звуку то, что стоит на ползунках.
    void apply();
    void surprise();
    /// Номер набора, свои после готовых, или -1.
    int chosen() const;
private:
    struct Calm *calm = nullptr;
    std::atomic<bool> want{false};
    bool loading(int i);
};
extern Nature nature;
/// Голос приветствия на английском, в большом зале. Молчит, если такого голоса в Windows нет.
void greetVoice(int hour, float volume);
void greetHush();

struct Scene {
    struct File { string name, sha; int height = 0; double size = 0; };
    string id;
    wstring title, credit;
    vector<File> videos, photos;
    File preview;
    string group;
    std::map<string, wstring> names;
    bool album() const { return !photos.empty(); }
    wstring name() const;
    wstring file() const; // скачанное видео или пусто
    vector<wstring> pictures() const; // снимки альбома или пусто, если скачаны не все
    vector<File> missing() const; // что ещё скачать
};
class Scenes {
public:
    vector<Scene> list;
    std::map<string, Pixels> previews;
    int version = 0;
    string loading;
    double part = 0;
    wstring error;
    bool asking = false;
    void refresh(bool again = false);
    void download(const string &id);
    void cancel() { *stopIt = true; }
    void remove(const string &id);
    const Scene *get(const string &id) const;
private:
    bool asked = false;
    std::shared_ptr<std::atomic<bool>> stopIt = std::make_shared<std::atomic<bool>>(false);
    static bool parse(const string &text, vector<Scene> &out);
    void showPreviews();
    void look();
    std::set<string> ready;
    std::set<string> asked2;
public:
    /// Сцена скачана целиком.
    bool have(const string &id) const { return ready.count(id) > 0; }
    void ownPreviews();
};
extern Scenes scenes;
extern const vector<std::pair<const char *, const wchar_t *>> shelves;
const string ownVideos = "own-videos", ownPhotos = "own-photos", ownMark = "own:"; // свои сцены
vector<wstring> myVideos();
/// Свои снимки; папка читается не чаще раза в несколько секунд.
const vector<wstring> &myPhotos(bool fresh = false);
extern const vector<int> paces;
wstring paceName(int seconds);

class Updater {
public:
    enum { Unknown, Checking, Latest, Available, Loading, Failed } state = Unknown;
    string version, notes, url, sha;
    double size = 0, part = 0;
    wstring error;
    void check(bool quiet);
    void install();
};
extern Updater updater;

/// Место в окне, которое можно нажать.
struct Area {
    string id;
    Box r;
    wstring hint;
    std::function<void()> click;
    std::function<void()> menu;
    std::function<void(int, Pt)> drag; // 0 начало, 1 ведут, 2 отпустили
    std::function<void()> twice;
};

/// Окно, которое рисует себя целиком и помнит, где что лежит.
class View {
public:
    virtual ~View() {}
    HWND h = nullptr;
    Painter p;
    float scale = 1; // пикселей в точке
    Pt mouse{-1, -1};
    string pressed;
    void repaint() { stale = true; }
    /// Подсказка появляется, когда мышь постоит на месте.
    void idle() { if (!over.empty() && now() - overSince > 0.7 && drawnAt < overSince + 0.7) stale = true; }
    void draw();
    bool hover(const string &id) const { return id == over && (pressed.empty() || pressed == id); }
    bool stale = true;
    double cost = 0; // сколько секунд ушло на рисование всего
    int draws = 0;
    double drawnAt = 0;

protected:
    vector<Area> areas;
    string over;
    double overSince = 0, movedAt = 0;
    virtual void paint() = 0;
    virtual void wheel(float turns, Pt at) {}
    virtual void moved() {}
    void area(const Area &a) { areas.push_back(a); }
    const Area *find(Pt at, bool menu = false) const;
    Pt point(LPARAM l) const { return {(short)LOWORD(l) / scale, (short)HIWORD(l) / scale}; }
    bool mouseMessage(UINT m, WPARAM w, LPARAM l);
    void rescan();
    void hintBubble();

    // общие кнопки
    void round(Pt c, float r, Icon i, const wstring &hint, std::function<void()> click, bool lit = false, bool primary = false);
    float chip(const string &id, float x, float y, const wstring &text, const wstring &hint, std::function<void()> click, bool lit = false, bool menu = false, float h = 20);
    void slider(const string &id, Box r, float value, const wstring &hint, std::function<void(float)> set, std::function<void()> reset = nullptr);
    void volumeBar(Box r);
    void waveBar(Box r, bool slim);
};

enum class Panel { None, List, Eq, Ambient, Settings, Tips, Calm, Welcome };
class MainWindow : public View {
public:
    Panel panel = Panel::List;
    float panelHeight = 260, widthWanted = 460;
    int left = CW_USEDEFAULT, top = CW_USEDEFAULT;
    void create();
    void open(Panel p);
    void toggle(Panel x) { open(panel == x ? Panel::None : x); }
    void fit();
    float head() const;
    void reveal();
    bool key(WPARAM vk, bool ctrl, bool shift);
    static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l);
    wstring search;
    bool searching = false;

protected:
    void paint() override;
    void wheel(float turns, Pt at) override;

private:
    float scroll = 0, room = 0, content = 0;
    int anchor = -1, dropAt = -1;
    bool dragging = false;
    Pt grabbed;
    ID2D1Bitmap *cover = nullptr;
    int coverId = -1, coverGen = -1;
    std::map<string, ID2D1Bitmap *> cards;
    int cardsVersion = -1, cardsGen = -1;
    void title(Box r);
    float tools(float right, float y, float step, float r);
    void classic(Box r);
    void future(Box r);
    void minimal(Box r);
    void art(Box r);
    float clock(Pt right, float size);
    void titles(Pt at, float size, float width, bool withTools);
    void controls(Box row, float play);
    void listPanel(Box r);
    void eqPanel(Box r);
    void ambientPanel(Box r);
    void settingsPanel(Box r);
    void tipsPanel(Box r);
    void trim(size_t from, Box body);
    void calmPanel(Box r);
    void welcomePanel(Box r);
    bool photoTab = false;
    vector<int> visible() const;
    void rowMenu();
    void scrollbar(Box r);
    LRESULT handle(UINT m, WPARAM w, LPARAM l);
};
extern MainWindow mainWindow;

class Stage : public View {
public:
    enum Mode { Video, Visual, Ambient, WebPage } mode = Video;
    bool shown = false, full = false;
    void show(Mode m);
    void hide();
    void toggle(Mode m) { if (shown && mode == m) hide(); else show(m); }
    void setFull(bool on);
    void playScene();
    void greet(bool on);
    bool greeting = false;
    void stepPhoto(int by);
    bool photo() const { return !slides.empty(); }
    void tick();
    void snapshot();
    void fitVideo();
    static LRESULT CALLBACK proc(HWND h, UINT m, WPARAM w, LPARAM l);

protected:
    void paint() override;
    void wheel(float turns, Pt at) override { player.setVolume(player.volume + turns * 0.05f); }
    void moved() override { awake = now(); }

private:
    void create();
    double awake = 0, last = 0;
    WINDOWPLACEMENT before = {sizeof(WINDOWPLACEMENT)};
    ID2D1Bitmap *frame = nullptr;
    int frameW = 0, frameH = 0, frameGen = -1;
    long long frameId = -1;
    const void *frameOf = nullptr;
    std::shared_ptr<Picture> picture;
public:
    std::unique_ptr<Deck> scene;
private:
    // снимки медленно сменяют друг друга и чуть заметно плывут
    struct Slide { Pixels px, haze; ID2D1Bitmap *b = nullptr, *back = nullptr; int gen = -1, n = 0; double since = 0; ~Slide(); };
    vector<wstring> slides;
    int slideAt = 0, slideSide = 0, slideTicket = 0, videoAt = 0;
    double slideNext = 0;
    std::unique_ptr<Slide> slide, slideOld;
    bool greeted = false;
    double greetSince = 0;
    void loadSlide(bool again);
    void drawSlide(Slide &s, Box r, float opacity);
    void greetCard(Box r);
    int slideWant() const;
    float travel = 0;
    void put(const std::shared_ptr<Picture> &p, const void *owner);
    void visual(Box r);
    void bar();
    void menu();
    LRESULT handle(UINT m, WPARAM w, LPARAM l);
};
extern Stage stage;

void chooseFiles(HWND owner);
void chooseFolder(HWND owner);
vector<string> pickFiles(HWND owner, const wstring &name, const wstring &kinds);
string pickFolder(HWND owner);
void pasteLink(HWND owner);
bool handleKey(WPARAM vk);
