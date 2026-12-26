// Общее для всей программы: строки, JSON, сеть, ссылки.
#pragma once
#include <windows.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <condition_variable>
#include <cstdint>
#include <deque>
#include <functional>
#include <map>
#include <memory>
#include <mutex>
#include <set>
#include <string>
#include <thread>
#include <vector>

using std::string;
using std::vector;
using std::wstring;

/// Текст на языке программы. Ключ: сам русский текст, {1} и {2} заменяются на `a` и `b`.
const wstring &T(const wstring &key);
wstring T(const wstring &key, const wstring &a, const wstring &b = L"");
struct Language { const char *code; const wchar_t *name; };
extern const vector<Language> languages;
/// Читает переводы, один раз при запуске. Пустой код: язык Windows.
void loadWords(const string &code);
bool setWords(const string &json);
extern string wordsLanguage;

wstring wide(const string &s);
string utf8(const wstring &s);
wstring lower(wstring s);
double now(); // секунды от запуска компьютера
wstring clockText(double seconds);
wstring shortNumber(double x);

/// Папка с настройками: %APPDATA%\Sonora или SONORA_HOME.
wstring dataFolder();
bool exists(const wstring &path);
double fileSize(const wstring &path); // или -1
bool readFile(const wstring &path, string &out);
/// Сначала во временный файл, потом на место: при сбое старый файл цел.
bool writeFile(const wstring &path, const string &data);
wstring fileName(const wstring &path);
wstring ending(const wstring &path); // «mp3», строчными

struct Json {
    enum Type { Null, Bool, Number, String, Array, Object } type = Null;
    bool b = false;
    double n = 0;
    string s;
    vector<Json> a;
    vector<std::pair<string, Json>> o;

    Json() {}
    Json(bool v) : type(Bool), b(v) {}
    Json(double v) : type(Number), n(v) {}
    Json(int v) : type(Number), n(v) {}
    Json(const string &v) : type(String), s(v) {}
    Json(const char *v) : type(String), s(v) {}
    static Json array() { Json j; j.type = Array; return j; }
    static Json object() { Json j; j.type = Object; return j; }
    const Json &operator[](const char *key) const;
    void set(const string &key, Json v);
    double number(double other = 0) const { return type == Number && std::isfinite(n) ? n : other; }
    bool flag(bool other = false) const { return type == Bool ? b : other; }
    string text(const string &other = "") const { return type == String ? s : other; }
    string dump() const;
    static bool parse(const string &text, Json &out);
};

string sha256(const wstring &file);
/// Скачивает по кускам. Возвращает код ответа или 0, если связи нет.
int httpGet(const string &url, const std::function<bool(const char *, size_t)> &sink, const std::atomic<bool> *cancel = nullptr);
/// Скачивает файл и сверяет сумму. Пустая строка: всё хорошо; «отмена», если отменили.
wstring fetchFile(const string &url, const wstring &to, double size, const string &sum, const std::function<void(double)> &progress, const std::atomic<bool> *cancel);

bool isLink(const string &s);
vector<string> findLinks(const string &text);
struct Url {
    string host;
    vector<string> path;
    std::map<string, string> query;
    bool ok = false;
    explicit Url(const string &link);
};
struct Embed {
    enum Kind { None, YouTube, Vimeo, Twitch, SoundCloud, Frame } kind = None;
    string service, id, list;
    int start = 0;
};
Embed embed(const string &link);
string embedPage(const Embed &e, double volume, double resume);
wstring linkTitle(const string &link);
wstring linkHost(const string &link);
int secondsIn(const string &s);

bool isVideoFile(const wstring &path);
bool isMediaFile(const wstring &path);
bool isPlaylistFile(const wstring &path);
bool isPhotoFile(const wstring &path);
/// Содержимое папки по порядку: «Серия 2» раньше, чем «Серия 10».
void collect(const wstring &path, vector<string> &out, bool (*wanted)(const wstring &), int deep = 0);
/// «0.10.0» новее, чем «0.9.1».
bool newer(const string &a, const string &b);
/// Текст в любой частой кодировке переводит в UTF-8.
string decodeText(const string &raw);
