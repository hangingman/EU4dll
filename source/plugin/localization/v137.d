module plugin.localization.v137;

// Localization proc8 for Linux v1.37.5 (item: Issue #19
// Localization port, proc8 only).
//
// Upstream (matanki-saito/EU4dll, develop) Plugin64/localization.cpp
// localizationProc8Injector rewrites the "Month Year" date text
// into "Year<0x0F>Month": at the point where the month text (with
// a trailing space) and the year text are about to be joined, it
// replaces the join with year + "\x0F" + month-without-the-last
// byte (localizationProc8Call). The single byte 0x0F is the
// game escape sequence for the year glyph.
//
// The upstream v1.37 byte pattern does not occur in the Linux
// binary (measured: 0 hits), so the site was located in the Linux
// binary itself. The binary keeps its symbol table:
// CEU3Date::GetLongStringMonthYear (VA 0x1379fd8) builds exactly
// "Month Year": it takes the month name from
// CGregorianDate::GetMonthString, appends the single-space
// literal (VA 0x28b7cb6), converts the year with CString(int)
// (call at VA 0x137a1a4) and joins the two with CString's
// operator+ (call at VA 0x137a1b4). The patch starts where the
// operator+ argument setup begins (VA 0x137a1a9) and covers the
// setup and the call (16 bytes); the stub hands the result
// object (R14), the month object ([RSP+0x20], "Month ") and the
// year object ([RSP], "1444") to the D helper, which stores
// year + 0x0F + month[0 .. $-1] into the result object. Control
// returns right after the skipped call (VA 0x137a1b9), where the
// game frees the two argument strings exactly as it would have
// after operator+: the helper leaves both intact (operator+
// would have moved from them; the cleanup's SSO self-pointer
// checks handle either state).
//
// The result object is raw storage until operator+ constructs
// it, so the helper first initialises it as an empty SSO string
// and then fills it through the game's own std::string::replace
// (derived at install time from the replace call inside the same
// function), which allocates with the string's allocator when
// the text grows past the SSO capacity. If no replace address
// was derived, short results still fit the SSO buffer directly.
//
// At the hook point the game's stack is 16-byte aligned for a
// call (prologue: five pushes and sub rsp, 0x80 from an entry
// rsp % 16 == 8), so the stub can call the D helper directly,
// in the same shape as the file_save v1.37.5 hooks.
//
// Callers of the hooked function number 23 (measured), among
// them CAlertManager::UpdateAlert (call at VA 0x19abf06), which
// is upstream proc6's confirmation scene (the truce alert): on
// Linux that scene's date text flows through this same
// function, so this hook reorders it as well and no separate
// proc6 port is needed for it. Upstream proc6's comma form
// itself comes from the LONG_EU3_DATE_STRING localisation
// template, not from code. Proc2, proc5 and proc10 are separate
// items and out of scope here. The old D translations under
// plugin.localization.* are v1.33.3-generation modules; this
// module does not enable them.

import plugin.constant : EU4Ver;

/// Build the reordered date text: the year bytes, the 0x0F
/// escape byte, then the month bytes without their last byte
/// (the trailing space the game appends). The month and year
/// texts are the game's escaped form and are treated as opaque
/// bytes. Pure.
ubyte[] buildMonthYearReordered(const(ubyte)[] monthText,
        const(ubyte)[] yearText)
{
    const monthBody = monthText.length > 0
        ? monthText[0 .. $ - 1] : monthText;
    auto result = new ubyte[yearText.length + 1 + monthBody.length];
    result[0 .. yearText.length] = yearText[];
    result[yearText.length] = 0x0F;
    result[yearText.length + 1 .. $] = monthBody[];
    return result;
}

unittest
{
    // "April " + "1447" -> "1447" 0x0F "April".
    assert(buildMonthYearReordered(cast(const(ubyte)[]) "April ",
            cast(const(ubyte)[]) "1447")
            == cast(ubyte[]) "1447\x0FApril");
    // A one-byte month body survives; only the space is dropped.
    assert(buildMonthYearReordered(cast(const(ubyte)[]) "M ",
            cast(const(ubyte)[]) "867")
            == cast(ubyte[]) "867\x0FM");
    // Escaped month bytes pass through untouched.
    assert(buildMonthYearReordered(
            cast(const(ubyte)[])[0x10, 0x82, 0x4E, 0x20],
            cast(const(ubyte)[]) "1444")
            == cast(ubyte[])[0x31, 0x34, 0x34, 0x34, 0x0F,
                0x10, 0x82, 0x4E]);
    // Empty month: the year and the marker remain.
    assert(buildMonthYearReordered([], cast(const(ubyte)[]) "1447")
            == cast(ubyte[]) "1447\x0F");
}

version (linux)
{
    import core.stdc.string : memcpy;
    import std.logger;
    import plugin.byte_pattern;
    import plugin.input : DllError;
    import plugin.patcher.patcher : PatchManager;

    private enum size_t MaxDateTextBytes = 4096;

    // Address of the D helper, called from the naked stub (the
    // stub loads the address from this __gshared global).
    private __gshared size_t localizationProc8V137CallAddress;
    private __gshared size_t localizationProc8V137ReturnAddress;

    // The game's std::string::replace(pos, count, text, length),
    // derived from a call site at install time.
    private alias StdStringReplaceFn = extern (C) void* function(
            void* self, size_t pos, size_t count,
            const(char)* text, size_t length);
    private __gshared StdStringReplaceFn localizationV137StringReplace;

    /// Proc8 helper: store year + 0x0F + month-without-its-last
    /// byte into the result string object. The object is raw
    /// storage (operator+ would have constructed it), so it is
    /// first initialised as an empty SSO string: whatever happens
    /// below, the game goes on to use and destroy it as a valid
    /// CString.
    extern (C) void localizationProc8V137Call(void* result,
            void* monthObject, void* yearObject)
    {
        if (result is null)
            return;
        *cast(void**) result = result + 0x10;
        *cast(size_t*)(result + 8) = 0;
        *cast(char*)(result + 0x10) = '\0';
        if (monthObject is null || yearObject is null)
            return;
        auto monthData = *cast(const(char)**) monthObject;
        const monthLength = *cast(size_t*)(monthObject + 8);
        auto yearData = *cast(const(char)**) yearObject;
        const yearLength = *cast(size_t*)(yearObject + 8);
        if (monthData is null || yearData is null
                || monthLength > MaxDateTextBytes
                || yearLength > MaxDateTextBytes)
            return;
        auto combined = buildMonthYearReordered(
                cast(const(ubyte)[]) monthData[0 .. monthLength],
                cast(const(ubyte)[]) yearData[0 .. yearLength]);
        if (combined.length == 0)
            return;
        auto replace = localizationV137StringReplace;
        if (replace !is null)
        {
            replace(result, 0, 0,
                    cast(const(char)*) combined.ptr, combined.length);
        }
        else if (combined.length <= 15)
        {
            // No derived replace: the SSO buffer takes it.
            memcpy(result + 0x10, combined.ptr, combined.length);
            (cast(char*) result)[0x10 + combined.length] = '\0';
            *cast(size_t*)(result + 8) = combined.length;
        }
    }

    extern (C) void localizationProc8V137_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                mov RDI, R14;
                lea RSI, [RSP + 0x20];
                mov RDX, RSP;
                lea R11, [localizationProc8V137CallAddress];
                mov R11, qword ptr [R11];
                call R11;
                lea R11, [localizationProc8V137ReturnAddress];
                jmp qword ptr [R11];
            }
        }
    }

    // Call target of the E8 call whose opcode sits at
    // callAddress: target = callAddress + 5 + rel32.
    private size_t callTarget(size_t callAddress)
    {
        return callAddress + 5 + *cast(int*)(callAddress + 1);
    }

    DllError localizationProc8V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionLocalizationProc8V137Injector = true;
            return e;
        }
        // CEU3Date::GetLongStringMonthYear, from the CString
        // built from the " " literal (VA 0x137a057) through the
        // std::string::replace call that puts the month text in
        // front of the space (VA 0x137a083, at +44). The mov esi
        // loads the literal's address (0x28b7cb6), which occurs
        // nowhere else. Unique in the v1.37.5 binary (verified
        // against the file: one hit).
        BytePattern.tempInstance().findPattern(
                "48 8D 7C 24 60 BE B6 7C 8B 02 E8 ? ? ? ? "
                ~ "48 8D 7C 24 20 E8 ? ? ? ? "
                ~ "48 8B 4C 24 40 4C 8B 44 24 48 48 8D 7C 24 60 "
                ~ "31 F6 31 D2 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1, "M Y → Y年M (v1.37.5)"))
        {
            e.unmatchdLocalizationProc8V137Injector = true;
            return e;
        }
        const funcAddress = BytePattern.tempInstance().getFirst().address;
        localizationV137StringReplace = cast(StdStringReplaceFn) callTarget(
                funcAddress + 44);

        // The hook site: from the year CString construction
        // (VA 0x137a19e) through the operator+ call
        // (VA 0x137a1b4). Unique in the v1.37.5 binary (verified
        // against the file: one hit). The patch starts at +11,
        // where the operator+ argument setup begins, and covers
        // the setup and the call (16 bytes).
        BytePattern.tempInstance().findPattern(
                "48 89 E7 44 89 E6 E8 ? ? ? ? "
                ~ "48 8D 74 24 20 48 89 E2 4C 89 F7 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1, "M Y → Y年M (v1.37.5)"))
        {
            e.unmatchdLocalizationProc8V137Injector = true;
            return e;
        }
        const address = BytePattern.tempInstance().getFirst().address;
        const hookAddress = address + 11;
        localizationProc8V137ReturnAddress = hookAddress + 16;
        PatchManager.instance().addJmpPatch(cast(void*) hookAddress,
                cast(void*)&localizationProc8V137_hook, 16);
        log(LogLevel.info,
                "[DIAGNOSTIC] Localization Proc8 v1.37.5 hook installed");
        return e;
    }

    /// Install the Localization proc8 v1.37.5 hook. A pattern
    /// that does not match flags the DllError and installs
    /// nothing. Failures are logged, not fatal, in the same shape
    /// as the other v1.37.5-only initialisers called from
    /// dllmain.
    void initLocalizationV137(EU4Ver eu4Version)
    {
        if (eu4Version != EU4Ver.v1_37_5)
            return;
        localizationProc8V137CallAddress = cast(
                size_t)&localizationProc8V137Call;

        const result = localizationProc8V137Injector(eu4Version);
        if (result.unmatchdLocalizationProc8V137Injector
                || result.versionLocalizationProc8V137Injector)
        {
            log(LogLevel.error,
                    "[DIAGNOSTIC] Localization v1.37.5 hooks not installed: Proc8");
        }
        else
        {
            log(LogLevel.info,
                    "[DIAGNOSTIC] Localization v1.37.5 hooks [OK]");
        }
    }
}
