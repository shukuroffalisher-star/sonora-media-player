#include "app.h"

#include "WebView2.h"
#include <shlwapi.h>

/// Обработчик WebView2: любой из них получает два значения.
template <class I, class A, class B> struct Handler : I {
    ULONG refs = 1;
    IID iid;
    std::function<void(A, B)> f;
    Handler(REFIID i, std::function<void(A, B)> g) : iid(i), f(std::move(g)) {}
    virtual ~Handler() {}
    HRESULT STDMETHODCALLTYPE QueryInterface(REFIID r, void **p) override {
        if (IsEqualIID(r, iid) || IsEqualIID(r, IID_IUnknown)) { *p = this; AddRef(); return S_OK; }
        *p = nullptr;
        return E_NOINTERFACE;
    }
    ULONG STDMETHODCALLTYPE AddRef() override { return ++refs; }
    ULONG STDMETHODCALLTYPE Release() override { ULONG n = --refs; if (!n) delete this; return n; }
    HRESULT STDMETHODCALLTYPE Invoke(A a, B b) override { f(a, b); return S_OK; }
};

struct Web::Impl {
    HWND parent = nullptr;
    string html;
    bool dead = false, sent = false, broken = false;
    double born = now();
    ICoreWebView2Environment *env = nullptr;
    ICoreWebView2Controller *ctl = nullptr;
    ICoreWebView2 *view = nullptr;
    string answer;
    bool fresh = false;
    ~Impl() { if (ctl) ctl->Close(), ctl->Release(); if (view) view->Release(); if (env) env->Release(); }
    void size() { RECT r; GetClientRect(parent, &r); if (ctl) ctl->put_Bounds(r); }
};
static const wchar_t *kHost = L"https://local.sonora.player/";

Web::Web(HWND parent, const Embed &e, double volume, double resume) : impl(std::make_shared<Impl>()) {
    impl->parent = parent;
    impl->html = embedPage(e, volume, resume);
    known = e.kind != Embed::Frame;
    playing = true;
    SetEnvironmentVariableW(L"WEBVIEW2_ADDITIONAL_BROWSER_ARGUMENTS", L"--autoplay-policy=no-user-gesture-required");
    typedef HRESULT(STDAPICALLTYPE * Make)(PCWSTR, PCWSTR, ICoreWebView2EnvironmentOptions *, ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler *);
    static HMODULE dll = LoadLibraryW(L"WebView2Loader.dll");
    Make make = dll ? (Make)(void *)GetProcAddress(dll, "CreateCoreWebView2EnvironmentWithOptions") : nullptr;
    auto s = impl;
    auto *onEnv = new Handler<ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, HRESULT, ICoreWebView2Environment *>(
        IID_ICoreWebView2CreateCoreWebView2EnvironmentCompletedHandler, [s](HRESULT r, ICoreWebView2Environment *env) {
            if (s->dead) return;
            if (FAILED(r) || !env) { s->broken = true; return; }
            env->AddRef();
            s->env = env;
            auto *onCtl = new Handler<ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, HRESULT, ICoreWebView2Controller *>(
                IID_ICoreWebView2CreateCoreWebView2ControllerCompletedHandler, [s](HRESULT r, ICoreWebView2Controller *c) {
                    if (s->dead) { if (c) c->Close(); return; }
                    if (FAILED(r) || !c) { s->broken = true; return; }
                    c->AddRef();
                    s->ctl = c;
                    c->get_CoreWebView2(&s->view);
                    s->size();
                    if (!s->view) { s->broken = true; return; }
                    ICoreWebView2Settings *set = nullptr;
                    if (SUCCEEDED(s->view->get_Settings(&set)) && set) { set->put_AreDevToolsEnabled(FALSE); set->put_IsStatusBarEnabled(FALSE); set->Release(); }
                    EventRegistrationToken t;
                    // страницу отдаём сами под своим адресом: YouTube требует, чтобы он был
                    s->view->AddWebResourceRequestedFilter(L"https://local.sonora.player/*", COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL);
                    auto *onAsk = new Handler<ICoreWebView2WebResourceRequestedEventHandler, ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *>(
                        IID_ICoreWebView2WebResourceRequestedEventHandler, [s](ICoreWebView2 *, ICoreWebView2WebResourceRequestedEventArgs *a) {
                            if (s->dead) return;
                            IStream *d = SHCreateMemStream((const BYTE *)s->html.data(), (UINT)s->html.size());
                            ICoreWebView2WebResourceResponse *w = nullptr;
                            if (SUCCEEDED(s->env->CreateWebResourceResponse(d, 200, L"OK", L"Content-Type: text/html; charset=utf-8", &w)) && w) { a->put_Response(w); w->Release(); }
                            if (d) d->Release();
                        });
                    s->view->add_WebResourceRequested(onAsk, &t);
                    onAsk->Release();
                    auto *onNew = new Handler<ICoreWebView2NewWindowRequestedEventHandler, ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *>(
                        IID_ICoreWebView2NewWindowRequestedEventHandler, [](ICoreWebView2 *, ICoreWebView2NewWindowRequestedEventArgs *a) {
                            LPWSTR u = nullptr;
                            a->put_Handled(TRUE);
                            if (SUCCEEDED(a->get_Uri(&u)) && u) { openPage(utf8(u)); CoTaskMemFree(u); }
                        });
                    s->view->add_NewWindowRequested(onNew, &t);
                    onNew->Release();
                    auto *onFull = new Handler<ICoreWebView2ContainsFullScreenElementChangedEventHandler, ICoreWebView2 *, IUnknown *>(
                        IID_ICoreWebView2ContainsFullScreenElementChangedEventHandler, [s](ICoreWebView2 *v, IUnknown *) {
                            BOOL on = FALSE;
                            v->get_ContainsFullScreenElement(&on);
                            post([s, on] { if (!s->dead) stage.setFull(on), s->size(); });
                        });
                    s->view->add_ContainsFullScreenElementChanged(onFull, &t);
                    onFull->Release();
                    s->view->Navigate(kHost);
                });
            env->CreateCoreWebView2Controller(s->parent, onCtl);
            onCtl->Release();
        });
    if (!make || FAILED(make(nullptr, (dataFolder() + L"\\WebView").c_str(), nullptr, onEnv))) impl->broken = true;
    onEnv->Release();
}
Web::~Web() {
    impl->dead = true;
    if (impl->ctl) impl->ctl->put_IsVisible(FALSE);
    // закрываем не из обработчика самой страницы
    auto s = impl;
    post([s] {});
}
void Web::resize() { impl->size(); }
void Web::run(const string &js) { if (impl->view) impl->view->ExecuteScript(wide(js).c_str(), nullptr); }
void Web::poll() {
    if (impl->broken) {
        failed = true;
        trouble = L"Для этого видео нужен компонент Microsoft WebView2";
        impl->broken = false;
        post([] {
            if (MessageBoxW(mainWindow.h, L"Чтобы показывать YouTube и похожие сайты прямо в Sonora, нужен бесплатный компонент Microsoft WebView2. "
                                          L"Музыка и видео с диска работают и без него.\n\nОткрыть страницу загрузки Microsoft?", L"Sonora Media Player", MB_YESNO | MB_ICONINFORMATION) == IDYES)
                openPage("https://developer.microsoft.com/microsoft-edge/webview2/");
        });
        return;
    }
    if (impl->fresh) {
        impl->fresh = false;
        impl->sent = false;
        Json j;
        if (Json::parse(impl->answer, j) && j.type == Json::Object) {
            known = j["u"].type == Json::Null;
            if (known) {
                playing = j["p"].flag(), ended = j["e"].flag(), live = j["l"].flag();
                time = std::max(0.0, j["t"].number());
                duration = live ? 0 : std::max(0.0, j["d"].number());
                title = wide(j["n"].text());
                int x = (int)j["x"].number();
                if (x) {
                    failed = true;
                    trouble = x == -1 ? L"Сайт не отвечает, проверьте интернет" : x == 101 || x == 150 ? L"YouTube не разрешает показывать это видео вне сайта" : x == 100 ? L"Видео удалено или закрыто" : L"Это видео не открылось, код " + std::to_wstring(x);
                }
            }
        }
    }
    double t = now();
    if (impl->view && t - asked > 0.4 && (!impl->sent || t - asked > 3)) {
        asked = t;
        impl->sent = true;
        auto s = impl;
        auto *h = new Handler<ICoreWebView2ExecuteScriptCompletedHandler, HRESULT, LPCWSTR>(IID_ICoreWebView2ExecuteScriptCompletedHandler, [s](HRESULT r, LPCWSTR text) {
            s->answer = SUCCEEDED(r) && text ? utf8(text) : "";
            s->fresh = true;
        });
        impl->view->ExecuteScript(L"window.sonora?sonora():null", h);
        h->Release();
    }
}
