module plugin.file_save.v137;

// FileSave display conversions for Linux v1.37.5 (item: Issue #19
// FileSave port, Proc5 / Proc6 / Proc7 / Proc9 / Proc10, plus a
// Proc1 equivalent and the Proc2 + Proc3 pair described below).
//
// Upstream (matanki-saito/EU4dll, develop) Plugin64/file_save.cpp
// hooks five places in the save/load menus and converts the text
// that is about to be displayed from UTF-8 to the game's escaped
// form (utf8ToEscapedStr2 / utf8ToEscapedStrP):
//
// - Proc7 (save dialog input field): in CIngameSaveMenu::SaveGame,
//   the text fetched from the input field is converted before it
//   is stored into the std::string the rest of the save flow uses.
// - Proc5 (save entry tooltip): in
//   CIngameSaveLoadMenuBase::GetToolTip, the std::string returned
//   by CSavegameItem::GetToolTip is converted before its data is
//   copied into the tooltip.
// - Proc6 (continue button tooltip): in
//   CFrontEndState::UpdateContinueButton, the CString produced
//   by PdxLocalizeAndReplace("CONTINUE_GAME", ...) is converted
//   right after that call returns, before "\n", the country
//   name and the date are appended. The appended parts come
//   from the save header and the game itself and are already
//   escaped, so converting after the appends would re-convert
//   them and break them; this return point is the only
//   possible site.
// - Proc9 (load confirmation, upstream ISSUE-258): in
//   CConfirmLoadSave's constructor, the CString produced by
//   PdxLocalize("CONFIRMLOADSAVETEXT", ...) is converted before
//   CInstantTextBox::ChangeString consumes it.
// - Proc10 (old-version warning, upstream ISSUE-258): in
//   CIngameLoadMenu::LoadGame, the CString produced by
//   PdxLocalize("SAVEGAME_WARNING_OLD_VERSION_DESC", ...) is
//   converted before CEU3Dialog::SetDescription consumes it.
//   Upstream hooks only one of the places that build this text;
//   the same single place is hooked here.
// - Proc1 (save file name, equivalent): upstream short-circuits
//   VFSCleanFileName, but in the Linux binary that function is
//   unreachable from the save flow. What actually mangles a
//   Japanese save name is CString::RemoveSpecialCharacters
//   (VA 0x254d05a), which folds every byte >= 0x80 to '?' or a
//   Latin-1 ASCII lookalike; the escape markers (0x10-0x13)
//   pass through, but payload bytes >= 0x80 (e.g. in "る") do
//   not. The function has twelve other callers, so instead of
//   touching the function itself, the two calls on the save
//   path are NOPed out: the one in CIngameSaveMenu::SaveGame
//   (on the name from the input field, right after the Proc7
//   conversion) and the one in
//   EU4SaveGameHelper::BuildFullSavePath (on the assembled
//   full path). Both are needed: the calls sit in series, so
//   patching only one leaves the other mangling the name. The
//   BuildFullSavePath call is patched inside the function
//   itself because the load flow uses the same function;
//   bypassing it only on the save side would make saved files
//   unfindable. The return value is unused at both sites. The
//   third call, in BuildSaveFileFolder, is left alone: it only
//   ever sees game-side identifier strings.
// - Proc2 + Proc3 (UTF-8 save file names, installed as a pair):
//   upstream converts the save name back to UTF-8 before the
//   file is written (Proc2) and converts the name-derived title
//   of each save entry to the escaped form before it is shown
//   (Proc3). Neither works alone: with only Proc2 the list
//   would draw real UTF-8 names as escaped text, and with only
//   Proc3 the titles of new saves would be converted twice.
//   In the Linux binary every path used inside
//   EU4SaveGameHelper::Save (VA 0x1284245) - the local and
//   ironman writes, the anonymous-namespace DoCloudSave it
//   dispatches to, and MoveLocalSaveToBackup - is built by
//   BuildFullSavePath from the name CString at the head of
//   SSaveGameParameters, and the final rename target is the
//   BuildFullSavePath result, so Proc2 converts that one
//   string, in place, at the entry of Save: escaped bytes to
//   UTF-8, only when the string carries an escape marker
//   (0x10-0x13). The parameters are a stack local of every
//   caller, so nothing outside the call observes the change.
//   Proc3 hooks the three CInstantTextBox::ChangeString calls
//   that set a save entry's title: in
//   CLocalSavegameItem's constructor, the RefreshList branch
//   (VA 0x1d2c383, text = the constructor's first CString
//   argument) and the save_game_title branch (VA 0x1d2c3cb,
//   text = the CBasicSaveInfo at this+0x228), and in
//   CCloudSavegameItem's constructor (VA 0x1d2d973, text = the
//   CString member at this+0x2b8). Tracing CBasicSaveInfo::
//   Setup showed the +0x228 title is always derived from the
//   file name Setup is given (path and extension stripped),
//   never read from the save file's header, so it is in the
//   on-disk name's encoding. The conversion is guarded the
//   same way at all three sites: pure ASCII is left alone,
//   and a string that already carries an escape marker is
//   already escaped (an old-format save name) and passes
//   through, which keeps old and new saves listed correctly
//   side by side. At the two sites whose string is used again
//   afterwards (the constructor argument at 0x1d2c383 and the
//   member at 0x1d2d973, which UpdateHeaderInfo reads as the
//   cloud file's key), the conversion is done on a copy held
//   in a scratch object; only the this+0x228 title, whose
//   consumers are display-only, is converted in place. The
//   pair is installed atomically (all four patterns must
//   match before any patch is written) and can be switched
//   off together with EU4DLL_UTF8_SAVE_NAMES=0. Overwriting
//   an old-format save writes a new UTF-8-named file and
//   leaves the old escaped-name file in place; the two then
//   appear as separate entries until the old one is deleted
//   by hand.
//
// The upstream v1.37 byte patterns do not occur in the Linux
// binary at all (measured: 0 hits each), so every site below was
// located in the Linux binary itself. The binary keeps its symbol
// table, which is what made the functions findable. All four
// sites convert a libstdc++ std::string layout object (the game's
// CString begins with one: data pointer at +0, size at +8,
// capacity / SSO buffer at +0x10, proven by the SSO self-pointer
// checks in the game's own cleanup code at each site).
//
// Each patch is the codebase's 14-byte absolute jump
// (PatchManager.addJmpPatch) padded over complete instructions;
// the naked stub replays the overwritten instructions, calling
// the conversion helper (and, where the span covers one, the
// original call target, whose address is derived from that call's
// rel32 at install time). At all five points the game's stack is
// 16-byte aligned for a call (verified from each prologue), so
// the stubs can call the D helpers directly, in the same shape as
// the main_text v1.37.5 hooks.
//
// The old D translations in plugin.file_save.proc5 / proc7 are
// v1.33.3-generation stubs whose hook bodies were never
// implemented; this module does not enable them. Proc8 is out
// of scope: the investigation showed the escaped format never
// collides with the forbidden-character removal it patches,
// so the Windows bug it fixes cannot occur on Linux.

import plugin.constant : EU4Ver;
import plugin.localization.escape_codec : decodeEscapedToUtf8,
    encodeUtf8ToEscaped;

/// True when every byte is below 0x80.
bool isPureAscii(const(ubyte)[] bytes)
{
    foreach (b; bytes)
        if (b >= 0x80)
            return false;
    return true;
}

enum ConvertAction
{
    none, // leave the string unchanged
    inPlace, // converted bytes fit the current capacity
    replace, // growth needed: hand the whole string to _M_replace
}

/// Decide how a string of the given byte length and capacity
/// would be converted, given the converted length. Pure.
ConvertAction planConversion(size_t originalLength,
        size_t convertedLength, size_t capacity)
{
    if (convertedLength == originalLength)
        return ConvertAction.none;
    if (convertedLength <= capacity)
        return ConvertAction.inPlace;
    return ConvertAction.replace;
}

/// Capacity of a libstdc++ std::string layout object: 15 when the
/// data pointer is the object's own SSO buffer (object + 0x10),
/// otherwise the capacity field at +0x10. Pure.
size_t stdStringCapacity(const(void)* dataPointer,
        const(void)* objectAddress, size_t capacityField)
{
    if (dataPointer == objectAddress + 0x10)
        return 15;
    return capacityField;
}

unittest
{
    assert(isPureAscii(cast(const(ubyte)[]) "SaveGame"));
    assert(isPureAscii([]));
    assert(!isPureAscii(cast(const(ubyte)[]) "戻る"));

    assert(planConversion(6, 6, 15) == ConvertAction.none);
    assert(planConversion(6, 5, 15) == ConvertAction.inPlace);
    assert(planConversion(6, 9, 15) == ConvertAction.inPlace);
    assert(planConversion(6, 16, 15) == ConvertAction.replace);
    assert(planConversion(40, 44, 63) == ConvertAction.inPlace);
    assert(planConversion(40, 64, 63) == ConvertAction.replace);

    auto object = cast(const(void)*) 0x1000;
    // SSO: data pointer is the object + 0x10 buffer itself.
    assert(stdStringCapacity(object + 0x10, object, 999) == 15);
    // Heap: the capacity field rules.
    assert(stdStringCapacity(object + 0x500, object, 63) == 63);
}

/// True when the bytes carry at least one escape marker
/// (0x10-0x13). Real UTF-8 text never contains these control
/// bytes, and every escaped non-ASCII character starts with
/// one, so the marker separates the game's escaped form from
/// plain UTF-8. Pure.
bool hasEscapeMarker(const(ubyte)[] bytes)
{
    foreach (b; bytes)
        if (b >= 0x10 && b <= 0x13)
            return true;
    return false;
}

/// Proc2 conversion, with its guard: escaped bytes to UTF-8.
/// Returns false (the caller leaves the string unchanged) when
/// the bytes carry no escape marker - pure ASCII such as an
/// autosave name, or a name that is already UTF-8 - or when
/// they cannot be decoded. Pure.
bool escapedToUtf8(const(ubyte)[] bytes, out ubyte[] utf8)
{
    utf8 = null;
    if (!hasEscapeMarker(bytes))
        return false;
    return decodeEscapedToUtf8(bytes, utf8);
}

/// Proc3 conversion, with its guard: UTF-8 to escaped bytes.
/// Returns false (the caller leaves the string unchanged)
/// when the bytes are pure ASCII, already carry an escape
/// marker (a title derived from an old-format escaped save
/// name is already in display form), or cannot be encoded.
/// Pure.
bool utf8ToEscapedGuarded(const(ubyte)[] bytes, out ubyte[] escaped)
{
    escaped = null;
    if (isPureAscii(bytes) || hasEscapeMarker(bytes))
        return false;
    return encodeUtf8ToEscaped(cast(const(char)[]) bytes, escaped);
}

/// On/off switch for the Proc2 + Proc3 pair
/// (EU4DLL_UTF8_SAVE_NAMES): on unless the value is exactly
/// "0", in the same shape as EU4DLL_REVERSE_BATTLE_NAME. The
/// pair shares one switch because either half alone breaks
/// the save list. Pure.
bool utf8SaveNamesEnabled(string value)
{
    return value != "0";
}

unittest
{
    assert(!hasEscapeMarker([]));
    assert(!hasEscapeMarker(cast(const(ubyte)[]) "autosave"));
    // The UTF-8 bytes of a Japanese name carry no marker.
    assert(!hasEscapeMarker(cast(const(ubyte)[]) "戻る"));
    assert(hasEscapeMarker(cast(const(ubyte)[])[0x10, 0x8B, 0x30]));
    assert(hasEscapeMarker(cast(const(ubyte)[])[0x13, 0x49, 0x53]));

    ubyte[] bytes;
    // Escaped -> UTF-8 (Proc2): the escaped form of 戻る.
    assert(escapedToUtf8(
            cast(const(ubyte)[])[0x11, 0x49, 0x62, 0x10, 0x8B, 0x30],
            bytes));
    assert(bytes == cast(ubyte[]) "戻る");
    // No marker: ASCII names and already-UTF-8 names pass.
    assert(!escapedToUtf8(cast(const(ubyte)[]) "autosave", bytes));
    assert(!escapedToUtf8(cast(const(ubyte)[]) "戻る", bytes));
    // A truncated escape sequence is left unchanged.
    assert(!escapedToUtf8(cast(const(ubyte)[])[0x10, 0x8B], bytes));

    // UTF-8 -> escaped (Proc3), and the round trip back.
    foreach (sample; ["戻る", "戦争と平和", "テストセーブ",
            "ID接続", "カトリック教会", "新規セーブ"])
    {
        ubyte[] escaped;
        assert(utf8ToEscapedGuarded(cast(const(ubyte)[]) sample,
                escaped), sample);
        assert(hasEscapeMarker(escaped), sample);
        ubyte[] back;
        assert(escapedToUtf8(escaped, back), sample);
        assert(back == cast(ubyte[]) sample, sample);
        // Already escaped (an old-format title): left alone.
        assert(!utf8ToEscapedGuarded(escaped, bytes), sample);
    }
    // Pure ASCII and broken UTF-8 are left unchanged.
    assert(!utf8ToEscapedGuarded(cast(const(ubyte)[]) "SaveGame",
            bytes));
    assert(!utf8ToEscapedGuarded(
            cast(const(ubyte)[]) "\xE6\x88", bytes));

    assert(utf8SaveNamesEnabled("1"));
    assert(utf8SaveNamesEnabled(null));
    assert(utf8SaveNamesEnabled(""));
    assert(!utf8SaveNamesEnabled("0"));
    assert(utf8SaveNamesEnabled("true"));
}

unittest
{
    // Proc5 overlap (design step 6): Proc5 converts the string
    // CSavegameItem::GetToolTip returns, which can carry a
    // title in the escaped form Proc3 produces. The Proc5
    // conversion (encodeUtf8ToEscaped over the bytes, via
    // fileSaveV137ConvertStringInPlace) only acts when the
    // bytes parse as UTF-8. The escaped forms of representative
    // Japanese save names do not parse as UTF-8, so Proc5
    // leaves them unchanged.
    foreach (sample; ["戻る", "戦争と平和", "テストセーブ",
            "日本語テスト", "カトリック教会", "セーブデータ"])
    {
        ubyte[] escaped;
        assert(utf8ToEscapedGuarded(cast(const(ubyte)[]) sample,
                escaped), sample);
        ubyte[] reconverted;
        assert(!encodeUtf8ToEscaped(cast(const(char)[]) escaped,
                reconverted), sample);
    }
    // Known limit, pinned: a character whose stored low byte
    // is a two-byte UTF-8 lead (0xC2-0xDF) and whose stored
    // high byte is a continuation byte (0x80-0xBF) makes the
    // escaped form parse as UTF-8. U+88C5 encodes to
    // [0x10, 0xC5, 0x88], which reads as U+0010 + U+0148 and
    // would be re-encoded if it ever reached the Proc5
    // conversion as display text. This is a property of the
    // escaped format itself, not of the Proc3 sites: the same
    // bytes are the game's internal form of the name with or
    // without this change.
    ubyte[] escaped;
    assert(utf8ToEscapedGuarded(cast(const(ubyte)[]) "装", escaped));
    assert(escaped == cast(ubyte[])[0x10, 0xC5, 0x88]);
    ubyte[] reconverted;
    assert(encodeUtf8ToEscaped(cast(const(char)[]) escaped,
            reconverted));
    assert(reconverted == cast(ubyte[])[0x10, 0x10, 0x48, 0xE1]);
}

version (linux)
{
    import core.stdc.string : memcpy, strlen;
    import std.format : format;
    import std.logger;
    import std.process : environment;
    import plugin.byte_pattern;
    import plugin.input : DllError;
    import plugin.patcher.patcher : PatchManager;

    private enum size_t MaxFileSaveTextBytes = 1 << 20;

    // Addresses of the D helpers, called from the naked stubs
    // (the main_text form: the stub loads the address from a
    // __gshared global and calls it).
    private __gshared size_t fileSaveV137ConvertTextAddress;
    private __gshared size_t fileSaveV137ConvertInPlaceAddress;
    private __gshared size_t fileSaveV137ConvertSaveNameAddress;
    private __gshared size_t fileSaveV137ConvertTitleInPlaceAddress;
    private __gshared size_t fileSaveV137ConvertTitleCopyAddress;

    // Game functions derived from call sites at install time.
    private alias StdStringCtorFn = extern (C) void* function(
            void* self, const(char)* text, const(void)* allocator);
    private alias StdStringReplaceFn = extern (C) void* function(
            void* self, size_t pos, size_t count,
            const(char)* text, size_t length);
    private alias ChangeStringFn = extern (C) void function(
            void* self, void* text, bool flag);
    private alias SetDescriptionFn = extern (C) void function(
            void* self, void* text);
    private alias CStringAppendFn = extern (C) void* function(
            void* self, const(char)* text);

    private __gshared StdStringCtorFn fileSaveV137StringCtor;
    private __gshared StdStringReplaceFn fileSaveV137StringReplace;
    private __gshared ChangeStringFn fileSaveV137ChangeString;
    private __gshared SetDescriptionFn fileSaveV137SetDescription;
    private __gshared CStringAppendFn fileSaveV137CStringAppend;

    // The ChangeString call target of the Proc3 sites, derived
    // from the local save_game_title call at install time.
    private __gshared ChangeStringFn fileSaveV137Proc3ChangeString;

    // Return addresses for the five stubs.
    private __gshared size_t fileSaveV137Proc7ReturnAddress;
    private __gshared size_t fileSaveV137Proc5ReturnAddress;
    private __gshared size_t fileSaveV137Proc6ReturnAddress;
    private __gshared size_t fileSaveV137Proc9ReturnAddress;
    private __gshared size_t fileSaveV137Proc10ReturnAddress;
    private __gshared size_t fileSaveV137Proc2ReturnAddress;
    private __gshared size_t fileSaveV137Proc3SiteAReturnAddress;
    private __gshared size_t fileSaveV137Proc3SiteBReturnAddress;
    private __gshared size_t fileSaveV137Proc3SiteCReturnAddress;

    // Scratch buffer for the Proc7 char* conversion (the upstream
    // form: one static temporary, reused on the game's main
    // thread, as with upstream's tmpZV2).
    private __gshared char* convertTextBuffer;
    private __gshared size_t convertTextBufferCapacity;

    // Scratch for the Proc3 copy conversion: one static
    // std::string layout object whose data points at a reused
    // heap buffer, in the same single-threaded shape as the
    // Proc7 scratch above. ChangeString reads it synchronously,
    // so the buffer only has to live for the duration of the
    // call the stub makes right after the conversion.
    private __gshared char* titleCopyBuffer;
    private __gshared size_t titleCopyBufferCapacity;
    private __gshared void[32] titleCopyObject;

    /// Proc7 helper: convert a NUL-terminated UTF-8 text to the
    /// escaped form. Returns the input unchanged when it is pure
    /// ASCII or cannot be encoded; otherwise returns a pointer
    /// to the shared scratch buffer holding the escaped text.
    extern (C) const(char)* fileSaveV137ConvertText(const(char)* text)
    {
        if (text is null)
            return text;
        const length = strlen(text);
        if (length == 0 || length > MaxFileSaveTextBytes)
            return text;
        auto bytes = cast(const(ubyte)[]) text[0 .. length];
        if (isPureAscii(bytes))
            return text;
        ubyte[] escaped;
        if (!encodeUtf8ToEscaped(cast(const(char)[]) bytes, escaped))
            return text;
        if (escaped.length + 1 > convertTextBufferCapacity)
        {
            import core.stdc.stdlib : free, malloc;

            free(convertTextBuffer);
            convertTextBuffer = cast(char*) malloc(escaped.length + 1);
            if (convertTextBuffer is null)
            {
                convertTextBufferCapacity = 0;
                return text;
            }
            convertTextBufferCapacity = escaped.length + 1;
        }
        memcpy(convertTextBuffer, escaped.ptr, escaped.length);
        convertTextBuffer[escaped.length] = '\0';
        return convertTextBuffer;
    }

    /// Proc5 / Proc6 / Proc9 / Proc10 helper: convert a std::string
    /// layout object in place (data at +0, size at +8, capacity
    /// or SSO buffer at +0x10) from UTF-8 to the escaped form.
    /// Returns the length the following game code should use:
    /// the converted length, or the original length when the
    /// string was left unchanged.
    extern (C) size_t fileSaveV137ConvertStringInPlace(void* object)
    {
        if (object is null)
            return 0;
        auto data = *cast(const(char)**) object;
        const length = *cast(size_t*)(object + 8);
        if (data is null || length == 0
                || length > MaxFileSaveTextBytes)
            return length;
        auto bytes = cast(const(ubyte)[]) data[0 .. length];
        if (isPureAscii(bytes))
            return length;
        ubyte[] escaped;
        if (!encodeUtf8ToEscaped(cast(const(char)[]) bytes, escaped))
            return length;
        const capacityField = *cast(size_t*)(object + 0x10);
        const capacity = stdStringCapacity(data, object, capacityField);
        final switch (planConversion(length, escaped.length, capacity))
        {
        case ConvertAction.none:
            return length;
        case ConvertAction.inPlace:
            // The data pointer already names the writable
            // buffer (the SSO buffer or the heap allocation).
            memcpy(cast(void*) data, escaped.ptr, escaped.length);
            (cast(char*) data)[escaped.length] = '\0';
            *cast(size_t*)(object + 8) = escaped.length;
            return escaped.length;
        case ConvertAction.replace:
            // Growth: let the game's own std::string _M_replace
            // reallocate with the string's allocator. Without a
            // derived address the string is left unchanged.
            auto replace = fileSaveV137StringReplace;
            if (replace is null)
                return length;
            replace(object, 0, length,
                    cast(const(char)*) escaped.ptr, escaped.length);
            return escaped.length;
        }
    }

    /// In-place conversion core for the Proc2 / Proc3 pair,
    /// parameterised by the guarded byte conversion. Same
    /// std::string layout handling as
    /// fileSaveV137ConvertStringInPlace; the string is left
    /// unchanged when the conversion declines (returns false).
    /// Returns the length the following game code should use.
    private size_t convertStringInPlaceGuarded(void* object,
            bool function(const(ubyte)[], out ubyte[]) convert)
    {
        if (object is null)
            return 0;
        auto data = *cast(const(char)**) object;
        const length = *cast(size_t*)(object + 8);
        if (data is null || length == 0
                || length > MaxFileSaveTextBytes)
            return length;
        ubyte[] converted;
        if (!convert(cast(const(ubyte)[]) data[0 .. length],
                converted))
            return length;
        const capacityField = *cast(size_t*)(object + 0x10);
        const capacity = stdStringCapacity(data, object, capacityField);
        final switch (planConversion(length, converted.length, capacity))
        {
        case ConvertAction.none:
            return length;
        case ConvertAction.inPlace:
            memcpy(cast(void*) data, converted.ptr, converted.length);
            (cast(char*) data)[converted.length] = '\0';
            *cast(size_t*)(object + 8) = converted.length;
            return converted.length;
        case ConvertAction.replace:
            auto replace = fileSaveV137StringReplace;
            if (replace is null)
                return length;
            replace(object, 0, length,
                    cast(const(char)*) converted.ptr, converted.length);
            return converted.length;
        }
    }

    /// Proc2 helper: convert the save name at the head of an
    /// SSaveGameParameters object (a CString, i.e. the same
    /// std::string layout) from the escaped form to UTF-8, in
    /// place. Called from the Save entry stub before the game
    /// builds any path from the name.
    extern (C) void fileSaveV137ConvertSaveName(void* parameters)
    {
        convertStringInPlaceGuarded(parameters, &escapedToUtf8);
    }

    /// Proc3 helper for the one site whose string is display
    /// only (the CBasicSaveInfo title): convert in place from
    /// UTF-8 to the escaped form, with the marker guard.
    extern (C) size_t fileSaveV137ConvertTitleInPlace(void* object)
    {
        return convertStringInPlaceGuarded(object,
                &utf8ToEscapedGuarded);
    }

    /// Proc3 helper for the sites whose string is used again
    /// after the call: convert a copy held in the scratch
    /// object and return the object ChangeString should read.
    /// Returns the source unchanged when the guarded conversion
    /// declines, so the stub can pass the result either way.
    extern (C) void* fileSaveV137ConvertTitleCopy(void* source)
    {
        if (source is null)
            return source;
        auto data = *cast(const(char)**) source;
        const length = *cast(size_t*)(source + 8);
        if (data is null || length == 0
                || length > MaxFileSaveTextBytes)
            return source;
        ubyte[] escaped;
        if (!utf8ToEscapedGuarded(
                cast(const(ubyte)[]) data[0 .. length], escaped))
            return source;
        if (escaped.length + 1 > titleCopyBufferCapacity)
        {
            import core.stdc.stdlib : free, malloc;

            free(titleCopyBuffer);
            titleCopyBuffer = cast(char*) malloc(escaped.length + 1);
            if (titleCopyBuffer is null)
            {
                titleCopyBufferCapacity = 0;
                return source;
            }
            titleCopyBufferCapacity = escaped.length + 1;
        }
        memcpy(titleCopyBuffer, escaped.ptr, escaped.length);
        titleCopyBuffer[escaped.length] = '\0';
        auto object = titleCopyObject.ptr;
        *cast(char**) object = titleCopyBuffer;
        *cast(size_t*)(object + 8) = escaped.length;
        *cast(size_t*)(object + 0x10) = titleCopyBufferCapacity - 1;
        return object;
    }

    extern (C)
    {
        // Proc7 stub. Entry: RAX = the object whose first field
        // is the input field's text (char*). The 18-byte patch
        // covers mov rsi,[rax], the two lea's and the std::string
        // constructor call; the stub converts the text, replays
        // the lea's and the call, and returns right after it.
        void fileSaveProc7V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    mov RDI, qword ptr [RAX];
                    lea R11, [fileSaveV137ConvertTextAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RSI, RAX;
                    lea RDI, [RSP + 0x30];
                    lea RDX, [RSP + 0x50];
                    lea R11, [fileSaveV137StringCtor];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea R11, [fileSaveV137Proc7ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc5 stub. Entry: RBX = the std::string returned by
        // CSavegameItem::GetToolTip (on the caller's stack),
        // R14 = the CToolTip. The 15-byte patch covers
        // mov rbx,[rbx], mov r15,[r14+8], mov rdi,rbx and the
        // strlen call; the helper returns the length the strlen
        // would have produced, so the stub only replays the
        // register moves.
        void fileSaveProc5V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    mov RDI, RBX;
                    lea R11, [fileSaveV137ConvertInPlaceAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RBX, qword ptr [RBX];
                    mov R15, qword ptr [R14 + 8];
                    mov RDI, RBX;
                    lea R11, [fileSaveV137Proc5ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc9 stub. Entry: the CString produced by PdxLocalize
        // is at [RSP], RBX = the CInstantTextBox. The 17-byte
        // patch covers the ChangeString argument setup, the call
        // itself and the following mov rdi,[rsp]; the stub
        // converts the string, replays the setup and the call,
        // and returns at the SSO cleanup compare.
        void fileSaveProc9V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    mov RDI, RSP;
                    lea R11, [fileSaveV137ConvertInPlaceAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RSI, RSP;
                    mov RDI, RBX;
                    xor EDX, EDX;
                    lea R11, [fileSaveV137ChangeString];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RDI, qword ptr [RSP];
                    lea R11, [fileSaveV137Proc9ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc10 stub. Entry: the CString produced by
        // PdxLocalize is at [RSP+0x28], R15 = the CEU3Dialog.
        // The 18-byte patch covers the SetDescription argument
        // setup, the call itself and the following lea rax; the
        // stub converts the string, replays the setup and the
        // call, and returns right after the lea.
        void fileSaveProc10V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    lea RDI, [RSP + 0x28];
                    lea R11, [fileSaveV137ConvertInPlaceAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea RSI, [RSP + 0x28];
                    mov RDI, R15;
                    lea R11, [fileSaveV137SetDescription];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea RAX, [RSP + 0x38];
                    lea R11, [fileSaveV137Proc10ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc6 stub. Entry: the CString produced by
        // PdxLocalizeAndReplace is at [RSP+0x08]. The 15-byte
        // patch covers lea rdi,[rsp+8], mov esi,"\n" and the
        // CString::operator+=(const char*) call; the stub
        // converts the string, replays the lea, the load and
        // the call, and returns right after it.
        void fileSaveProc6V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    lea RDI, [RSP + 0x08];
                    lea R11, [fileSaveV137ConvertInPlaceAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea RDI, [RSP + 0x08];
                    mov ESI, 0x27D2DAE;
                    lea R11, [fileSaveV137CStringAppend];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea R11, [fileSaveV137Proc6ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }
    }

    extern (C)
    {
        // Proc2 stub, at the entry of EU4SaveGameHelper::Save.
        // The 16-byte patch covers the prologue through
        // mov r15,rdi; the stub replays it (RDI still holds the
        // parameters pointer), converts the name at its head,
        // and returns right after.
        void fileSaveProc2V137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    push RBP;
                    push R15;
                    push R14;
                    push RBX;
                    sub RSP, 0x2B8;
                    mov R15, RDI;
                    lea R11, [fileSaveV137ConvertSaveNameAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea R11, [fileSaveV137Proc2ReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc3 site A stub (RefreshList branch of the local
        // item constructor). Entry: RAX = the text box,
        // R15 = the constructor's first CString argument. The
        // 15-byte patch covers the argument setup, the
        // ChangeString call and the jump to the epilogue that
        // follows it; the stub converts a copy of the argument,
        // replays the call, and returns at the epilogue (the
        // jump target, not the fall-through). The text box
        // pointer is stacked twice so the helper call keeps
        // the stack 16-byte aligned.
        void fileSaveProc3SiteAV137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    push RAX;
                    push RAX;
                    mov RDI, R15;
                    lea R11, [fileSaveV137ConvertTitleCopyAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RSI, RAX;
                    pop RDI;
                    pop RAX;
                    xor EDX, EDX;
                    lea R11, [fileSaveV137Proc3ChangeString];
                    mov R11, qword ptr [R11];
                    call R11;
                    lea R11, [fileSaveV137Proc3SiteAReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc3 site B stub (save_game_title branch of the
        // local item constructor). Entry: RBP = the text box
        // or null, R14 = the CBasicSaveInfo (its first member
        // is the title string). The 18-byte patch covers the
        // null test and branch, the argument setup and the
        // ChangeString call; the stub replays the test,
        // converts the title in place, replays the call, and
        // returns right after it.
        void fileSaveProc3SiteBV137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    test RBP, RBP;
                    jz done;
                    mov RDI, R14;
                    lea R11, [fileSaveV137ConvertTitleInPlaceAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RDI, RBP;
                    mov RSI, R14;
                    xor EDX, EDX;
                    lea R11, [fileSaveV137Proc3ChangeString];
                    mov R11, qword ptr [R11];
                    call R11;
                done:
                    lea R11, [fileSaveV137Proc3SiteBReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }

        // Proc3 site C stub (cloud item constructor). Entry:
        // RAX = the text box or null, R13 = the CString member
        // at this+0x2b8. The 18-byte patch covers the null
        // test and branch, the argument setup and the
        // ChangeString call; the stub replays the test,
        // converts a copy of the member, replays the call, and
        // returns right after it.
        void fileSaveProc3SiteCV137_hook()
        {
            version (X86_64)
            {
                asm
                {
                    naked;
                    test RAX, RAX;
                    jz done;
                    push RAX;
                    push RAX;
                    mov RDI, R13;
                    lea R11, [fileSaveV137ConvertTitleCopyAddress];
                    mov R11, qword ptr [R11];
                    call R11;
                    mov RSI, RAX;
                    pop RDI;
                    pop RAX;
                    xor EDX, EDX;
                    lea R11, [fileSaveV137Proc3ChangeString];
                    mov R11, qword ptr [R11];
                    call R11;
                done:
                    lea R11, [fileSaveV137Proc3SiteCReturnAddress];
                    jmp qword ptr [R11];
                }
            }
        }
    }

    // Call target of the E8 call whose opcode sits at
    // callAddress: target = callAddress + 5 + rel32.
    private size_t callTarget(size_t callAddress)
    {
        return callAddress + 5 + *cast(int*)(callAddress + 1);
    }

    DllError fileSaveProc7V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc7Injector = true;
            return e;
        }
        // CIngameSaveMenu::SaveGame, from the text fetch
        // (VA 0x1cdcbe4) through the Trim call; unique in the
        // v1.37.5 binary (verified against the file: one hit).
        BytePattern.tempInstance().findPattern(
                "48 8B 30 48 8D 7C 24 30 48 8D 54 24 50 E8 ? ? ? ? "
                ~ "48 8D 7C 24 30 E8 ? ? ? ? 48 8D BC 24 90 00 00 00 "
                ~ "48 8D 74 24 30 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "セーブダイアログでのインプットテキストエリア (v1.37.5)"))
        {
            e.unmatchdFileSaveProc7Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        // The std::string constructor call is at +13.
        fileSaveV137StringCtor = cast(StdStringCtorFn) callTarget(address + 13);
        fileSaveV137Proc7ReturnAddress = address + 18;
        PatchManager.instance().addJmpPatch(cast(void*) address,
                cast(void*)&fileSaveProc7V137_hook, 18);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc7 v1.37.5 hook installed");
        return e;
    }

    DllError fileSaveProc5V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc5Injector = true;
            return e;
        }
        // CIngameSaveLoadMenuBase::GetToolTip, from the
        // CSavegameItem::GetToolTip call (VA 0x1cdc825) through
        // the second _M_replace call; unique in the v1.37.5
        // binary (verified against the file: one hit). The hook
        // point is +16, right after the GetToolTip call.
        BytePattern.tempInstance().findPattern(
                "48 8B 33 48 8D 5C 24 08 48 89 DF E8 ? ? ? ? "
                ~ "48 8B 1B 4D 8B 7E 08 48 89 DF E8 ? ? ? ? "
                ~ "4C 89 F7 31 F6 4C 89 FA 48 89 D9 49 89 C0 E8 ? ? ? ? "
                ~ "4C 8B 7C 24 28 BB 20 00 00 00 4C 01 F3 4D 8B 66 28 "
                ~ "4C 89 FF E8 20 70 06 FF 48 89 DF 31 F6 4C 89 E2 "
                ~ "4C 89 F9 49 89 C0 E8 AD 76 8C 00");
        if (!BytePattern.tempInstance().hasSize(1,
                "ダイアログでのセーブエントリのツールチップを表示できるようにする2 (v1.37.5)"))
        {
            e.unmatchdFileSaveProc5Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        // The first _M_replace call is at +45; the growth path of
        // every FileSave v1.37.5 conversion uses it.
        fileSaveV137StringReplace = cast(StdStringReplaceFn) callTarget(
                address + 45);
        const hookAddress = address + 16;
        fileSaveV137Proc5ReturnAddress = hookAddress + 15;
        PatchManager.instance().addJmpPatch(cast(void*) hookAddress,
                cast(void*)&fileSaveProc5V137_hook, 15);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc5 v1.37.5 hook installed");
        return e;
    }

    DllError fileSaveProc9V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc9Injector = true;
            return e;
        }
        // CConfirmLoadSave constructor, from the text box fetch
        // (VA 0x1d2b104) through the ChangeString call. The
        // CONFIRMLOADSAVETEXT key load (mov esi, 0x276f76e) is
        // inside the pattern; the key is referenced nowhere else
        // in the binary. Unique (verified: one hit). The hook
        // point is +30, right after the PdxLocalize call.
        BytePattern.tempInstance().findPattern(
                "FF 90 C0 00 00 00 48 89 C3 48 89 E7 BE 6E F7 76 02 "
                ~ "BA 80 81 85 02 4C 89 F1 E8 ? ? ? ? "
                ~ "48 89 E6 48 89 DF 31 D2 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "ISSUE-258 ロード確認ダイアログ (v1.37.5)"))
        {
            e.unmatchdFileSaveProc9Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        // The ChangeString call is at +38.
        fileSaveV137ChangeString = cast(ChangeStringFn) callTarget(
                address + 38);
        const hookAddress = address + 30;
        fileSaveV137Proc9ReturnAddress = hookAddress + 17;
        PatchManager.instance().addJmpPatch(cast(void*) hookAddress,
                cast(void*)&fileSaveProc9V137_hook, 17);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc9 v1.37.5 hook installed");
        return e;
    }

    DllError fileSaveProc10V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc10Injector = true;
            return e;
        }
        // CIngameLoadMenu::LoadGame, from the PdxLocalize result
        // setup (VA 0x1cddb28) through the SetDescription call.
        // The SAVEGAME_WARNING_OLD_VERSION_DESC key load
        // (mov esi, 0x275fb6c) is inside the pattern. Unique
        // (verified: one hit). The hook point is +23, right
        // after the PdxLocalize call.
        BytePattern.tempInstance().findPattern(
                "48 8D 7C 24 28 BE 6C FB 75 02 BA 80 81 85 02 "
                ~ "48 89 D9 E8 ? ? ? ? 48 8D 74 24 28 4C 89 FF "
                ~ "E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "ISSUE-258 旧バージョン警告 (v1.37.5)"))
        {
            e.unmatchdFileSaveProc10Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        // The SetDescription call is at +31.
        fileSaveV137SetDescription = cast(SetDescriptionFn) callTarget(
                address + 31);
        const hookAddress = address + 23;
        fileSaveV137Proc10ReturnAddress = hookAddress + 18;
        PatchManager.instance().addJmpPatch(cast(void*) hookAddress,
                cast(void*)&fileSaveProc10V137_hook, 18);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc10 v1.37.5 hook installed");
        return e;
    }

    DllError fileSaveProc6V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc6Injector = true;
            return e;
        }
        // CFrontEndState::UpdateContinueButton, from the
        // PdxLocalizeAndReplace argument setup (VA 0x1c69b89)
        // through the CString::operator+= call that appends
        // "\n". The CONTINUE_GAME key load
        // (mov esi, 0x275d915) is inside the pattern. Unique
        // in the v1.37.5 binary (verified against the file:
        // one hit). The hook point is +19, right after the
        // PdxLocalizeAndReplace call.
        BytePattern.tempInstance().findPattern(
                "48 8D 7C 24 08 BE 15 D9 75 02 31 D2 31 C9 E8 ? ? ? ? "
                ~ "48 8D 7C 24 08 BE AE 2D 7D 02 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "スタート画面でのコンティニューのツールチップ (v1.37.5)"))
        {
            e.unmatchdFileSaveProc6Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        // The operator+= call is at +29.
        fileSaveV137CStringAppend = cast(CStringAppendFn) callTarget(
                address + 29);
        const hookAddress = address + 19;
        fileSaveV137Proc6ReturnAddress = hookAddress + 15;
        PatchManager.instance().addJmpPatch(cast(void*) hookAddress,
                cast(void*)&fileSaveProc6V137_hook, 15);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc6 v1.37.5 hook installed");
        return e;
    }

    DllError fileSaveProc1V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc1Injector = true;
            return e;
        }
        // CIngameSaveMenu::SaveGame: lea rdi,[rsp+0x30], then
        // the RemoveSpecialCharacters call at +5
        // (VA 0x1cdcbfb), then lea rdi,[rsp+0x90]. The rel32
        // is part of the pattern: wildcarded, the same shape
        // matches seven places. Unique in the v1.37.5 binary
        // (verified against the file: one hit).
        BytePattern.tempInstance().findPattern(
                "48 8D 7C 24 30 E8 5A 04 87 00 48 8D BC 24 90 00 00 00");
        if (!BytePattern.tempInstance().hasSize(1,
                "セーブ名の特殊文字除去の呼び出し (SaveGame) (v1.37.5)"))
        {
            e.unmatchdFileSaveProc1Injector = true;
            return e;
        }
        const saveGameAddress = BytePattern.tempInstance()
            .getFirst().address;
        // EU4SaveGameHelper::BuildFullSavePath: mov rdi,r14,
        // then the RemoveSpecialCharacters call at +3
        // (VA 0x12833cb), then lea rax,[rsp+0x78]. Same
        // wildcard caveat as above: the concrete rel32 keeps
        // this unique (one hit).
        BytePattern.tempInstance().findPattern(
                "4C 89 F7 E8 8A 9C 2C 01 48 8D 44 24 78");
        if (!BytePattern.tempInstance().hasSize(1,
                "セーブ名の特殊文字除去の呼び出し (BuildFullSavePath) (v1.37.5)"))
        {
            e.unmatchdFileSaveProc1Injector = true;
            return e;
        }
        const buildPathAddress = BytePattern.tempInstance()
            .getFirst().address;
        // Both sites are confirmed before either is patched:
        // the two calls sit in series, so patching only one
        // would leave the other mangling the name.
        PatchManager.instance().addPatch(cast(void*)(saveGameAddress + 5),
                cast(ubyte[])[0x90, 0x90, 0x90, 0x90, 0x90]);
        PatchManager.instance().addPatch(cast(void*)(buildPathAddress + 3),
                cast(ubyte[])[0x90, 0x90, 0x90, 0x90, 0x90]);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc1 v1.37.5 patch installed");
        return e;
    }

    /// Proc2 + Proc3 are installed as a unit: all four
    /// patterns are confirmed before any patch is written,
    /// because either half without the other (or a partially
    /// installed Proc3) leaves the save list showing wrong
    /// names. A mismatch flags both DllError fields and
    /// installs nothing.
    DllError fileSaveProc2Proc3V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionFileSaveProc2Injector = true;
            e.versionFileSaveProc3Injector = true;
            return e;
        }
        // Proc2: the entry of EU4SaveGameHelper::Save
        // (VA 0x1284245), from the prologue through the
        // CScopedBusyCursor construction call; the concrete
        // rel32 of that call is part of the pattern. Unique
        // in the v1.37.5 binary (verified against the file:
        // one hit).
        BytePattern.tempInstance().findPattern(
                "55 41 57 41 56 53 48 81 EC B8 02 00 00 49 89 FF "
                ~ "48 8D 7C 24 08 E8 23 6E EA FF");
        if (!BytePattern.tempInstance().hasSize(1,
                "ファイル名をUTF-8に変換して保存できるようにする (v1.37.5)"))
        {
            e.unmatchdFileSaveProc2Injector = true;
            e.unmatchdFileSaveProc3Injector = true;
            return e;
        }
        const saveAddress = BytePattern.tempInstance().getFirst().address;
        // Proc3 site A: CLocalSavegameItem constructor,
        // RefreshList branch, from mov rdi,rax (VA 0x1d2c37b)
        // through the ChangeString call and the jump to the
        // epilogue. The concrete rel32 is part of the pattern.
        // Unique (verified: one hit).
        BytePattern.tempInstance().findPattern(
                "48 89 C7 4C 89 FE 31 D2 E8 BA F0 35 00 EB 71");
        if (!BytePattern.tempInstance().hasSize(1,
                "ダイアログでのセーブエントリのタイトルを表示できるようにする (一覧) (v1.37.5)"))
        {
            e.unmatchdFileSaveProc2Injector = true;
            e.unmatchdFileSaveProc3Injector = true;
            return e;
        }
        const siteAAddress = BytePattern.tempInstance().getFirst().address;
        // Proc3 site B: the same constructor, save_game_title
        // branch, from the text box null test (VA 0x1d2c3be)
        // through the ChangeString call. Unique (one hit).
        BytePattern.tempInstance().findPattern(
                "48 85 ED 74 0D 48 89 EF 4C 89 F6 31 D2 "
                ~ "E8 72 F0 35 00");
        if (!BytePattern.tempInstance().hasSize(1,
                "ダイアログでのセーブエントリのタイトルを表示できるようにする (タイトル欄) (v1.37.5)"))
        {
            e.unmatchdFileSaveProc2Injector = true;
            e.unmatchdFileSaveProc3Injector = true;
            return e;
        }
        const siteBAddress = BytePattern.tempInstance().getFirst().address;
        // Proc3 site C: CCloudSavegameItem constructor, from
        // the text box null test (VA 0x1d2d966) through the
        // ChangeString call. Unique (one hit).
        BytePattern.tempInstance().findPattern(
                "48 85 C0 74 0D 48 89 C7 4C 89 EE 31 D2 "
                ~ "E8 CA DA 35 00");
        if (!BytePattern.tempInstance().hasSize(1,
                "ダイアログでのセーブエントリのタイトルを表示できるようにする (クラウド) (v1.37.5)"))
        {
            e.unmatchdFileSaveProc2Injector = true;
            e.unmatchdFileSaveProc3Injector = true;
            return e;
        }
        const siteCAddress = BytePattern.tempInstance().getFirst().address;

        // All four sites confirmed; only now patch. The
        // ChangeString call is at +13 from site B's start.
        fileSaveV137Proc3ChangeString = cast(ChangeStringFn) callTarget(
                siteBAddress + 13);
        fileSaveV137Proc2ReturnAddress = saveAddress + 16;
        PatchManager.instance().addJmpPatch(cast(void*) saveAddress,
                cast(void*)&fileSaveProc2V137_hook, 16);
        // Site A's span ends after a short jump to the
        // constructor epilogue; the return address follows
        // that jump's rel8 (at +14) instead of falling through.
        fileSaveV137Proc3SiteAReturnAddress = siteAAddress + 15
            + *cast(byte*)(siteAAddress + 14);
        PatchManager.instance().addJmpPatch(cast(void*) siteAAddress,
                cast(void*)&fileSaveProc3SiteAV137_hook, 15);
        fileSaveV137Proc3SiteBReturnAddress = siteBAddress + 18;
        PatchManager.instance().addJmpPatch(cast(void*) siteBAddress,
                cast(void*)&fileSaveProc3SiteBV137_hook, 18);
        fileSaveV137Proc3SiteCReturnAddress = siteCAddress + 18;
        PatchManager.instance().addJmpPatch(cast(void*) siteCAddress,
                cast(void*)&fileSaveProc3SiteCV137_hook, 18);
        log(LogLevel.info,
                "[DIAGNOSTIC] FileSave Proc2/Proc3 v1.37.5 hooks installed");
        return e;
    }

    /// Install the FileSave v1.37.5 hooks. Each injector is
    /// independent: a pattern that does not match flags its own
    /// DllError and leaves the other hooks alone. Failures are
    /// logged, not fatal, in the same shape as the other
    /// v1.37.5-only initialisers called from dllmain.
    void initFileSaveV137(EU4Ver eu4Version)
    {
        if (eu4Version != EU4Ver.v1_37_5)
            return;
        fileSaveV137ConvertTextAddress = cast(size_t)&fileSaveV137ConvertText;
        fileSaveV137ConvertInPlaceAddress = cast(
                size_t)&fileSaveV137ConvertStringInPlace;
        fileSaveV137ConvertSaveNameAddress = cast(
                size_t)&fileSaveV137ConvertSaveName;
        fileSaveV137ConvertTitleInPlaceAddress = cast(
                size_t)&fileSaveV137ConvertTitleInPlace;
        fileSaveV137ConvertTitleCopyAddress = cast(
                size_t)&fileSaveV137ConvertTitleCopy;

        DllError result;
        // Proc5 first: its site also yields the _M_replace
        // address the other conversions use when text grows.
        result = result | fileSaveProc5V137Injector(eu4Version);
        result = result | fileSaveProc6V137Injector(eu4Version);
        result = result | fileSaveProc7V137Injector(eu4Version);
        result = result | fileSaveProc9V137Injector(eu4Version);
        result = result | fileSaveProc10V137Injector(eu4Version);
        result = result | fileSaveProc1V137Injector(eu4Version);
        // Proc2 + Proc3 last, as a pair, and only when the
        // shared switch is on (it is on by default).
        if (utf8SaveNamesEnabled(environment.get(
                "EU4DLL_UTF8_SAVE_NAMES")))
        {
            result = result | fileSaveProc2Proc3V137Injector(eu4Version);
        }
        else
        {
            log(LogLevel.info,
                    "[DIAGNOSTIC] EU4DLL_UTF8_SAVE_NAMES=0; "
                    ~ "skipping FileSave Proc2/Proc3 v1.37.5 hooks");
        }

        string[] failed;
        if (result.unmatchdFileSaveProc5Injector
                || result.versionFileSaveProc5Injector)
            failed ~= "Proc5";
        if (result.unmatchdFileSaveProc6Injector
                || result.versionFileSaveProc6Injector)
            failed ~= "Proc6";
        if (result.unmatchdFileSaveProc7Injector
                || result.versionFileSaveProc7Injector)
            failed ~= "Proc7";
        if (result.unmatchdFileSaveProc9Injector
                || result.versionFileSaveProc9Injector)
            failed ~= "Proc9";
        if (result.unmatchdFileSaveProc10Injector
                || result.versionFileSaveProc10Injector)
            failed ~= "Proc10";
        if (result.unmatchdFileSaveProc1Injector
                || result.versionFileSaveProc1Injector)
            failed ~= "Proc1";
        if (result.unmatchdFileSaveProc2Injector
                || result.versionFileSaveProc2Injector)
            failed ~= "Proc2";
        if (result.unmatchdFileSaveProc3Injector
                || result.versionFileSaveProc3Injector)
            failed ~= "Proc3";
        if (failed.length)
        {
            import std.array : join;

            log(LogLevel.error, format(
                    "[DIAGNOSTIC] FileSave v1.37.5 hooks not installed: %s",
                    failed.join(", ")));
        }
        else
        {
            log(LogLevel.info,
                    "[DIAGNOSTIC] FileSave v1.37.5 hooks [OK]");
        }
    }
}
else
{
    void initFileSaveV137(EU4Ver eu4Version) {}
}
