module plugin.file_save.v137;

// FileSave display conversions for Linux v1.37.5 (item: Issue #19
// FileSave port, Proc5 / Proc6 / Proc7 / Proc9 / Proc10, plus a
// Proc1 equivalent described below).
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
// implemented; this module does not enable them. Proc2, Proc3
// and Proc8 are out of scope here: their Linux conversion
// points are not yet pinned down.

import plugin.constant : EU4Ver;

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

version (linux)
{
    import core.stdc.string : memcpy, strlen;
    import std.format : format;
    import std.logger;
    import plugin.byte_pattern;
    import plugin.input : DllError;
    import plugin.localization.escape_codec : encodeUtf8ToEscaped;
    import plugin.patcher.patcher : PatchManager;

    private enum size_t MaxFileSaveTextBytes = 1 << 20;

    // Addresses of the D helpers, called from the naked stubs
    // (the main_text form: the stub loads the address from a
    // __gshared global and calls it).
    private __gshared size_t fileSaveV137ConvertTextAddress;
    private __gshared size_t fileSaveV137ConvertInPlaceAddress;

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

    // Return addresses for the five stubs.
    private __gshared size_t fileSaveV137Proc7ReturnAddress;
    private __gshared size_t fileSaveV137Proc5ReturnAddress;
    private __gshared size_t fileSaveV137Proc6ReturnAddress;
    private __gshared size_t fileSaveV137Proc9ReturnAddress;
    private __gshared size_t fileSaveV137Proc10ReturnAddress;

    // Scratch buffer for the Proc7 char* conversion (the upstream
    // form: one static temporary, reused on the game's main
    // thread, as with upstream's tmpZV2).
    private __gshared char* convertTextBuffer;
    private __gshared size_t convertTextBufferCapacity;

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

        DllError result;
        // Proc5 first: its site also yields the _M_replace
        // address the other conversions use when text grows.
        result = result | fileSaveProc5V137Injector(eu4Version);
        result = result | fileSaveProc6V137Injector(eu4Version);
        result = result | fileSaveProc7V137Injector(eu4Version);
        result = result | fileSaveProc9V137Injector(eu4Version);
        result = result | fileSaveProc10V137Injector(eu4Version);
        result = result | fileSaveProc1V137Injector(eu4Version);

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
