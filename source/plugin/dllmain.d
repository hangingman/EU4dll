module plugin.dllmain;

import std.logger; // std.logger全体をインポート
import std.stdio;
import core.stdc.stdlib;
import core.sys.posix.unistd : write;
import std.process;
import plugin.byte_pattern;
import plugin.constant; // RunOptionsを使うので必要
import plugin.misc;
import plugin.input : DllError; // DllErrorをインポート
import plugin.mod; // 翻訳MOD読み込みのために追加

// import freck.streams.filestream; // freck-streams を削除

import Font = plugin.font;
import TextView = plugin.main_text;
import MapAdj = plugin.map_adjustment;
import MapJustify = plugin.map_justify;
import MapView = plugin.map_view;
import Input = plugin.input.entry; // 修正
import InputBackspace = plugin.input.backspace;
import InputText = plugin.input.text_input;
import IME = plugin.ime;
import PopupCharOnMap = plugin.map_popup;
import DateFormat = plugin.date;
import ListFieldAdj = plugin.list_field_adjustment;
import ListFieldAdjV137 = plugin.list_field_adjustment_v137;
import NameOrder = plugin.localization.entry; // 修正
import ReloadTrace = plugin.localization.reload_trace;
import SetTextHook = plugin.localization.settext_hook;
import LocalizeEscape = plugin.localization.localize_escape_hook;
import LocalizationV137 = plugin.localization.v137;
import TextBufferWrap = plugin.text_buffer_wrap;
import ButtonAndToolTip = plugin.tooltip_and_button;
import EventDialog = plugin.event_dialog;
import FileSave = plugin.file_save.entry; // 修正
import FileSaveV137 = plugin.file_save.v137;
import TooltipAndButtonV137 = plugin.tooltip_and_button.v137;
import Options = plugin.options;
import PluginVersion = plugin.plugin_version;

// Decode enablement: Font.init / TextView.init run by default. The
// environment variable EU4DLL_ENABLE_DECODE=0 opts out (item 15 wired
// this as opt-in with "=1"; the owner decided on 2026-11-21 to flip the
// default so translation mods work without setting the variable). The
// decision is a pure helper so it can be unit tested without starting
// EU4.
bool decodeEnabled(string value)
{
    return value != "0";
}

// IME locale fix (experimental): neither the game nor SDL 2.0.4 ever
// calls setlocale, so XOpenIM runs under the "C" locale and never
// connects to an external input method (fcitx5). Setting LC_CTYPE from
// the environment here -- inside the crt_constructor, i.e. before main
// and therefore before SDL_Init -- fills that missing step. Opt-in via
// EU4DLL_IME_FIX=1 (same shape as the EU4DLL_SKIP_TRANSLATIONS check
// in hijackProcess); unset or any other value keeps the old behaviour.
// Only LC_CTYPE is touched: LC_NUMERIC and friends keep the C locale,
// so number and date formatting in the game is unaffected.
bool imeFixEnabled(string value)
{
    return value == "1";
}

// Applies the IME locale fix and logs each step so a single test run
// shows how far the locale setup got. Called only when imeFixEnabled.
void applyImeLocaleFix()
{
    import core.stdc.locale : setlocale, LC_CTYPE;
    import core.sys.posix.dlfcn : dlopen, dlsym, RTLD_NOW;
    import std.string : fromStringz;

    static string localeName(const(char)* p)
    {
        return p is null ? "(null)" : fromStringz(p).idup;
    }

    std.logger.info("[DIAGNOSTIC] EU4DLL_IME_FIX=1; locale before fix: ",
            localeName(setlocale(LC_CTYPE, null)));
    std.logger.info("[DIAGNOSTIC] setlocale(LC_CTYPE, \"\") -> ",
            localeName(setlocale(LC_CTYPE, "")));

    // Diagnostics only: ask libX11 whether this locale can use an
    // external input method, and take the modifiers from XMODIFIERS
    // explicitly instead of relying on Xlib's implicit read at
    // XOpenIM time. Failures are logged and the game continues.
    alias XSupportsLocaleFn = extern (C) int function();
    alias XSetLocaleModifiersFn = extern (C) char* function(const(char)*);

    auto x11 = dlopen("libX11.so.6", RTLD_NOW);
    if (x11 is null)
    {
        std.logger.info("[DIAGNOSTIC] dlopen(libX11.so.6) failed; ",
                "skipping XSupportsLocale / XSetLocaleModifiers");
        return;
    }
    auto supportsLocale = cast(XSupportsLocaleFn) dlsym(x11, "XSupportsLocale");
    if (supportsLocale !is null)
    {
        std.logger.info("[DIAGNOSTIC] XSupportsLocale() -> ",
                supportsLocale() != 0 ? "True" : "False");
    }
    auto setLocaleModifiers = cast(XSetLocaleModifiersFn) dlsym(x11,
            "XSetLocaleModifiers");
    if (setLocaleModifiers !is null)
    {
        std.logger.info("[DIAGNOSTIC] XSetLocaleModifiers(\"\") -> ",
                localeName(setLocaleModifiers("")));
    }
}

// True when any injector flag in a DllError is set.
bool dllErrorHasAny(DllError error)
{
    foreach (field; error.tupleof)
    {
        if (field)
            return true;
    }
    return false;
}

unittest
{
    assert(decodeEnabled("1"));
    assert(decodeEnabled(null));
    assert(decodeEnabled(""));
    assert(!decodeEnabled("0"));
    assert(decodeEnabled("true"));

    assert(imeFixEnabled("1"));
    assert(!imeFixEnabled(null));
    assert(!imeFixEnabled(""));
    assert(!imeFixEnabled("0"));
    assert(!imeFixEnabled("true"));

    DllError clean;
    assert(!dllErrorHasAny(clean));
    DllError failed;
    failed.versionMainTextProc1Injector = true;
    assert(dllErrorHasAny(failed));
}

// Preload guard: Steam starts the game through a chain of helper
// processes (the Paradox launcher, Steam runtime tools, ...), and
// LD_PRELOAD puts this DLL into every one of them. hijackProcess()
// ends in exit(-1) when the EU4 version check fails, which is always
// the case outside the game itself, so each helper died instantly and
// the game never started (measured: LD_PRELOAD=<this .so> /bin/true
// exited with 255). The constructor therefore first checks whether
// the current process is the EU4 executable and stays completely
// inert otherwise: no patches, no log setup, no translation loading,
// no exit. Behaviour inside the game is unchanged.
bool isEu4ExecutablePath(string exePath)
{
    import std.path : baseName;

    return exePath.length > 0 && baseName(exePath) == "eu4";
}

// True only when the running process is the EU4 executable
// (std.file.thisExePath reads /proc/self/exe). If the path cannot
// be determined, the process is treated as "not EU4" so the DLL stays
// inert instead of risking an exit(-1) in an unknown host process.
bool currentProcessIsEu4()
{
    import std.file : thisExePath;

    try
    {
        return isEu4ExecutablePath(thisExePath());
    }
    catch (Exception)
    {
        return false;
    }
}

unittest
{
    assert(isEu4ExecutablePath("/home/user/Europa Universalis IV/eu4"));
    assert(isEu4ExecutablePath("eu4"));
    assert(!isEu4ExecutablePath("/usr/bin/true"));
    assert(!isEu4ExecutablePath("/opt/steam/steam"));
    assert(!isEu4ExecutablePath("/games/eu4.sh"));
    assert(!isEu4ExecutablePath(""));
}

extern (C):

pragma(crt_constructor)
void hijack()
{
    // unittestのときは処理を何もしない
    version (unittest)
    {
        // NOP
    }
    else
    {
        // Stay inert in every process that is not the game itself.
        // hijackProcess() has no other caller, so guarding this entry
        // covers every path into it.
        if (!currentProcessIsEu4())
        {
            return;
        }
        enum msg = "[DIAGNOSTIC-RAW] crt_constructor entered\n";
        write(2, msg.ptr, msg.length);
        hijackProcess();
    }
}

void hijackProcess()
{
    enum msg = "[DIAGNOSTIC-RAW] hijackProcess entered\n";
    write(2, msg.ptr, msg.length);

    // std.logger の設定
    // ログファイルへの出力設定
    // sharedLog に FileLogger を設定
    std.logger.sharedLog = new shared FileLogger("pattern_eu4jps.log", LogLevel.trace);

    // IME locale fix: this still runs inside the crt_constructor,
    // before main, so the setlocale lands before SDL_Init / XOpenIM.
    // It must stay above every other initialiser.
    if (imeFixEnabled(environment.get("EU4DLL_IME_FIX")))
    {
        applyImeLocaleFix();
    }

    DllError success;

    // versionを文字列から取得
    EU4Ver eu4Version = Misc.getVersion(); // 今回のテストでコメントアウトを解除

    // 翻訳MODの読み込み
    auto skipTranslations = environment.get("EU4DLL_SKIP_TRANSLATIONS");
    if (skipTranslations == "1")
    {
        std.logger.info("[DIAGNOSTIC] EU4DLL_SKIP_TRANSLATIONS=1; skipping loadTranslationMods()");
    }
    else
    {
        loadTranslationMods();
    }

    ReloadTrace.initReloadTrace(eu4Version);
    SetTextHook.initSetTextHook(eu4Version);
    LocalizeEscape.initLocalizeEscapeHook(eu4Version);
    LocalizationV137.initLocalizationV137(eu4Version);
    TextBufferWrap.initTextBufferWrap(eu4Version);
    FileSaveV137.initFileSaveV137(eu4Version);

    // 入力した文字をutf8からエスケープ列へ変換する（上流Input Proc1のv1.37.5移植）
    success = success | InputText.initInputTextInput(eu4Version);
    // Listの切り捨て位置の補正（issue-99、Linux版 v1.37.5 のみ）
    success = success | ListFieldAdjV137.initListFieldAdjustmentV137(eu4Version);

    // ツールチップの「§R- 」末尾の空白をノーブレークスペースに変える（上流 TooltipAndButton Proc6 の v1.37.5 移植）
    success = success | TooltipAndButtonV137.initTooltipAndButtonV137(eu4Version);

    // Decode enablement: run the font and main text initialisers by
    // default; EU4DLL_ENABLE_DECODE=0 skips them. Upstream order is
    // Font before TextView. Failures are aggregated into `success` and
    // logged, but are NOT fatal here: an injector that has no matching
    // case for the running version returns a version/unmatched error
    // and applies no patch, and making that exit(-1) would break
    // startup on versions the decode hooks do not cover yet. The
    // PluginVersion gate below remains the fatal one.
    if (decodeEnabled(environment.get("EU4DLL_ENABLE_DECODE")))
    {
        std.logger.info("[DIAGNOSTIC] Decode enabled (default; EU4DLL_ENABLE_DECODE=0 opts out); calling Font.init and TextView.init");
        DllError decodeResult;
        decodeResult = decodeResult | Font.init(eu4Version);
        decodeResult = decodeResult | TextView.init(eu4Version);
        success = success | decodeResult;
        if (dllErrorHasAny(decodeResult))
        {
            std.logger.error("[DIAGNOSTIC] Decode init reported injector errors; "
                ~ "no decode patch is active for the failed injectors "
                ~ "(see memory-bank/details/decode_optin_enablement.md). Continuing startup.");
        }
        else
        {
            std.logger.info("[DIAGNOSTIC] Decode init [OK]");
        }
    }
    else
    {
        std.logger.info("[DIAGNOSTIC] EU4DLL_ENABLE_DECODE=0; skipping Font.init / TextView.init");
    }

    // マップ文字位置調整
    success = success | MapAdj.init(eu4Version);

    // マップ文字justify
    success = success | MapJustify.init(eu4Version);

    // マップ文字表示
    success = success | MapView.init(eu4Version);

    // TODO: その他
    // success |= Misc.init(eu4Version); // Misc.init is not defined in misc.d

    // TODO: 入力修正（Input.init の旧 proc 群は未移植のため無効のまま）
    // success = success | Input.init(eu4Version);

    // バックスペース処理の修正（上流 Plugin64 の Input Proc2）
    success = success | InputBackspace.initInputBackspace(eu4Version);

    // TODO: IME修正
    // success = success | IME.init(eu4Version);

    // TODO: ツールチップとボタン
    // success = success | ButtonAndToolTip.init(eu4Version);

    // TODO: ツールチップ追加処理
    // success |= ToolTipApx.init(eu4Version);

    // TODO: マップ上のポップアップ文字
    // success = success | PopupCharOnMap.init(eu4Version);

    // TODO: issue-19の修正
    // success |= InputIssue19.init(eu4Version);

    // TODO: イベントダイアログの修正とマップ上の修正
    // success = success | EventDialog.init(eu4Version);

    // TODO: ファイルセーブ関連
    // success = success | FileSave.init(eu4Version);

    // TODO: オプションの読み込み
    // TODO: options.d内のDLLエラーフラグは未実装のためコメントアウト
    // success = success | Options.init(eu4Version);

    success = success | DateFormat.init(eu4Version);

    // TODO: Listの文字調整（issue-99）
    // success = success | ListFieldAdj.init(eu4Version);

    // TODO: 名前の順序(issue-98)
    // success = success | NameOrder.init(eu4Version);

    // TODO: プラグインバージョン情報の初期化
    bool pluginVersionInitResult = PluginVersion.init(eu4Version);
    if (!pluginVersionInitResult)
    {
        // PluginVersion.initが失敗した場合、DllErrorにエラーフラグを設定する（ここでは仮に何もしない）
        // success.versionPluginVersionProc1Injector = true; // DllErrorの構造変更が必要になるため、一時的にコメントアウト
        std.logger.error("PluginVersion.init failed.");
    }

    if (pluginVersionInitResult) // PluginVersion.initの結果を直接判定
    {
        std.logger.info("DLL [OK]");
    }
    else
    {
        std.logger.error("DLL [NG] (PluginVersion.init failed)");
        exit(-1);
    }
}
