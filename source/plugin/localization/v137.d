module plugin.localization.v137;

// Localization proc8, proc2 and proc5 for Linux v1.37.5
// (item: Issue #19 Localization port).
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
// Proc5 (added last) swaps the monarch name order: upstream
// localizationProc5Call checks whether the surname text the
// game appends carries the Japanese localisation mod's marker
// (a 0xBF byte, the inverted question mark, right after the
// leading space, from dynasty data written as "¿Oda") and, if
// so, stores surname + first name instead of the normal
// first name + surname. In the Linux binary, CMonarch::
// GetFullName (symbol at VA 0x16889f6) builds exactly that:
// the result holds the first name, a local string holds
// " " + the surname, and one CString::operator+=(CString&&)
// call (VA 0x1688b15) joins them. The port replaces that
// call's target with a D function of the same signature, in
// the same shape as proc2: it reads both strings without
// moving from the local (the game destroys it right after
// the call), and when the appended text is at least 3 bytes
// and its second byte is 0xBF, stores appended[2 .. $] + the
// result's current text into the result, built with the
// game's own string constructor and operator+=, whose
// addresses (and the original operator+= and operator
// delete) are derived from the call sites inside the
// matched region of GetFullName. Without the marker the
// original operator+= runs unchanged, so data that does not
// use the marker is unaffected.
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
// template, not from code. Proc10 is a separate item and out
// of scope here. The old D translations under
// plugin.localization.* are v1.33.3-generation modules; this
// module does not enable them.
//
// Proc2 (added on top of the proc8 port) reverses the battle
// name: upstream localizationProc2Call builds
// string(src).substr(1) + the current result text and stores
// it back, turning "Battle of <province>" into
// "<province>Battle of" for word orders that put the place
// first. In the Linux binary, CCombat::GetName (symbol at
// VA 0xf05b32) appends the localised word (BATTLE_OF, or
// SIEGE_OF / OCCUPATION_OF for sieges) to the result string,
// then appends a temporary string holding " " + the province
// name with a single CString::operator+=(CString&&) call
// (VA 0xf05c0b) that all three keys pass through. The port
// replaces that call's target with a D function of the same
// signature (through a MAP_32BIT relay within rel32 range,
// the form proven by the ReloadTrace and LocalizeEscape
// hooks), which reads both strings without moving from the
// temporary -- the game destroys the temporary right after
// the call -- and stores temporary[1 .. $] + the result's
// current text into the result. The new text is built with
// the game's own string constructor and operator+=, whose
// addresses are derived from the call sites inside the
// matched region of GetName, and moved into the result
// object (the old heap buffer is freed with the game's
// operator delete, the same check the game's own cleanup
// code performs). If the temporary is empty or does not
// start with a space, the original operator+= runs
// unchanged. Reversal is on by default and
// EU4DLL_REVERSE_BATTLE_NAME=0 opts out at init time; the
// upstream Ini option is not ported, as this is the only
// item it would feed and upstream's default is enabled too.
// The war overview tooltip (CWarOverviewBattleEntry::
// GetToolTip) assembles the name on its own and is out of
// scope here.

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

/// True unless the value is "0": the battle-name reversal
/// (proc2) is on by default and the environment variable
/// EU4DLL_REVERSE_BATTLE_NAME=0 opts out. The decision is a
/// pure helper so it can be unit tested without starting EU4,
/// in the same shape as dllmain's decodeEnabled.
bool battleNameReverseEnabled(string value)
{
    return value != "0";
}

unittest
{
    assert(battleNameReverseEnabled("1"));
    assert(battleNameReverseEnabled(null));
    assert(battleNameReverseEnabled(""));
    assert(!battleNameReverseEnabled("0"));
    assert(battleNameReverseEnabled("true"));
}

/// Build the reversed battle name: the temporary text without
/// its first byte (the leading space the game prepends to the
/// province name), then the result's current text (the
/// localised battle word). Both texts are the game's escaped
/// form and are treated as opaque bytes. The caller checks
/// the guard first (temporary non-empty, first byte a space),
/// so the temporary always has at least one byte here. Pure.
ubyte[] buildBattleNameReversed(const(ubyte)[] temporaryText,
        const(ubyte)[] currentText)
{
    auto result = new ubyte[temporaryText.length - 1
        + currentText.length];
    result[0 .. temporaryText.length - 1] = temporaryText[1 .. $];
    result[temporaryText.length - 1 .. $] = currentText[];
    return result;
}

unittest
{
    // " Provence" + "Battle of" -> "ProvenceBattle of".
    assert(buildBattleNameReversed(cast(const(ubyte)[]) " Provence",
            cast(const(ubyte)[]) "Battle of")
            == cast(ubyte[]) "ProvenceBattle of");
    // A temporary holding only the space leaves the result text.
    assert(buildBattleNameReversed(cast(const(ubyte)[]) " ",
            cast(const(ubyte)[]) "Battle of")
            == cast(ubyte[]) "Battle of");
    // Escaped bytes pass through untouched.
    assert(buildBattleNameReversed(
            cast(const(ubyte)[])[0x20, 0x10, 0x82, 0x4E],
            cast(const(ubyte)[])[0x10, 0x90, 0x21])
            == cast(ubyte[])[0x10, 0x82, 0x4E, 0x10, 0x90, 0x21]);
}

/// True when the surname text the game is about to append
/// (" " + surname) carries the swap marker of upstream
/// proc5: at least 3 bytes, with the second byte 0xBF (the
/// inverted question mark the Japanese localisation data
/// puts in front of the surname). Pure.
bool hasSurnameSwapMarker(const(ubyte)[] appendedText)
{
    return appendedText.length >= 3 && appendedText[1] == 0xBF;
}

unittest
{
    assert(hasSurnameSwapMarker(
            cast(const(ubyte)[])[0x20, 0xBF, 'O', 'd', 'a']));
    // No marker: a plain space + surname stays in normal order.
    assert(!hasSurnameSwapMarker(cast(const(ubyte)[]) " Smith"));
    // Too short to hold a surname behind the marker.
    assert(!hasSurnameSwapMarker(cast(const(ubyte)[])[0x20, 0xBF]));
    assert(!hasSurnameSwapMarker(cast(const(ubyte)[]) " "));
    assert(!hasSurnameSwapMarker([]));
}

/// Build the swapped full name: the appended text without
/// its first two bytes (the leading space and the 0xBF
/// marker), then the result's current text (the first name).
/// Both texts are the game's escaped form and are treated as
/// opaque bytes. The caller checks hasSurnameSwapMarker
/// first, so the appended text always has at least 3 bytes
/// here. Pure.
ubyte[] buildFullNameSwapped(const(ubyte)[] appendedText,
        const(ubyte)[] currentText)
{
    auto result = new ubyte[appendedText.length - 2
        + currentText.length];
    result[0 .. appendedText.length - 2] = appendedText[2 .. $];
    result[appendedText.length - 2 .. $] = currentText[];
    return result;
}

unittest
{
    // " ¿Oda" + "Nobunaga" -> "OdaNobunaga".
    assert(buildFullNameSwapped(
            cast(const(ubyte)[])[0x20, 0xBF, 'O', 'd', 'a'],
            cast(const(ubyte)[]) "Nobunaga")
            == cast(ubyte[]) "OdaNobunaga");
    // Escaped bytes pass through untouched.
    assert(buildFullNameSwapped(
            cast(const(ubyte)[])[0x20, 0xBF, 0x10, 0x82, 0x4E],
            cast(const(ubyte)[])[0x10, 0x90, 0x21])
            == cast(ubyte[])[0x10, 0x82, 0x4E, 0x10, 0x90, 0x21]);
}

version (linux)
{
    import core.stdc.string : memcpy;
    import core.sys.linux.sys.mman;
    import std.exception : enforce;
    import std.logger;
    import std.process : environment;
    import plugin.byte_pattern;
    import plugin.input : DllError;
    import plugin.patcher.patcher : PatchManager, makeCall, patch_memory;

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

    // ---- Proc2: battle name reversal ----

    private enum size_t MaxBattleNameBytes = 4096;
    private enum size_t CallPatchLength = 5;

    // The game's own string functions, derived at install time
    // from the call sites inside CCombat::GetName (see the
    // injector below): the basic_string constructor, CString's
    // operator+=(const CString&), the original
    // operator+=(CString&&) and operator delete.
    private alias GameCStringCtorFn = extern (C) void* function(
            void* self, const(char)* text, const(void)* allocator);
    private alias GameCStringAppendFn = extern (C) void* function(
            void* self, const(void)* rhs);
    private alias GameCStringAppendRvalueFn = extern (C) void* function(
            void* self, void* rhs);
    private alias GameOperatorDeleteFn = extern (C) void function(void* ptr);

    private __gshared GameCStringCtorFn localizationProc2V137CStringCtor;
    private __gshared GameCStringAppendFn localizationProc2V137Append;
    private __gshared GameCStringAppendRvalueFn localizationProc2V137OriginalAppend;
    private __gshared GameOperatorDeleteFn localizationProc2V137OperatorDelete;
    // Stand-in for the allocator argument of the string
    // constructor: std::allocator is stateless, and the game
    // itself passes an arbitrary object address at this site.
    private __gshared ubyte localizationProc2V137AllocatorDummy;

    /// Replacement for the CString::operator+=(CString&&) call
    /// at the end of CCombat::GetName, with the same signature:
    /// store the temporary text (" " + province name) without
    /// its leading space, followed by the result's current text
    /// (the localised battle word), into the result, and return
    /// the result. The temporary is only read, never moved
    /// from: the game destroys it right after the call, exactly
    /// as it would after the original operator+=. When the
    /// temporary is empty or does not start with a space, the
    /// original operator+= runs unchanged.
    extern (C) void* localizationProc2V137Replace(void* result,
            void* temporary)
    {
        if (result is null || temporary is null)
            return localizationProc2V137OriginalAppend(result, temporary);
        auto tempData = *cast(const(char)**) temporary;
        const tempLength = *cast(size_t*)(temporary + 8);
        auto resultData = *cast(const(char)**) result;
        const resultLength = *cast(size_t*)(result + 8);
        if (tempData is null || resultData is null
                || tempLength == 0 || tempData[0] != ' '
                || tempLength > MaxBattleNameBytes
                || resultLength > MaxBattleNameBytes)
            return localizationProc2V137OriginalAppend(result, temporary);

        auto combined = buildBattleNameReversed(
                cast(const(ubyte)[]) tempData[0 .. tempLength],
                cast(const(ubyte)[]) resultData[0 .. resultLength]);

        // Build a fresh string holding the combined text with
        // the game's own constructor and operator+=, then move
        // it into the result object: free the result's heap
        // buffer if it has one (the check the game's own
        // cleanup code performs), copy the representation and
        // fix the SSO self-pointer. The combined bytes were
        // copied out above, so freeing the old buffer is safe.
        ubyte[32] builtStorage;
        auto built = cast(void*) builtStorage.ptr;
        localizationProc2V137CStringCtor(built, "",
                &localizationProc2V137AllocatorDummy);
        if (combined.length)
        {
            // A read-only view of the combined bytes in string
            // layout: operator+= reads only the data pointer
            // and the length of its argument (verified against
            // the binary), the capacity field is never read.
            ubyte[32] viewStorage;
            auto view = cast(void*) viewStorage.ptr;
            *cast(void**) view = cast(void*) combined.ptr;
            *cast(size_t*)(view + 8) = combined.length;
            *cast(size_t*)(view + 16) = combined.length;
            localizationProc2V137Append(built, view);
        }
        if (resultData != result + 0x10)
            localizationProc2V137OperatorDelete(cast(void*) resultData);
        memcpy(result, builtStorage.ptr, builtStorage.length);
        if (*cast(void**) result == built + 0x10)
            *cast(void**) result = result + 0x10;
        return result;
    }

    private bool fitsRel32(void* fromAddress, void* toAddress)
    {
        auto distance = cast(long) toAddress
            - (cast(long) fromAddress + cast(long) CallPatchLength);
        return distance >= -2147483648L && distance <= 2147483647L;
    }

    // Relay within rel32 range of the game code that forwards
    // to the D replacement function: mov rax, <address>;
    // jmp rax. The call that reaches the relay has already
    // pushed its return address, so the replacement function
    // sees exactly the stack of a direct call. Same form as
    // the ReloadTrace and LocalizeEscape entry trampolines.
    private void* makeCallRelay(void* nearAddress, void* callback)
    {
        auto pageSize = 4096UL;
        auto hint = cast(void*)(cast(size_t) nearAddress & ~(pageSize - 1));
        auto memory = mmap(hint, 16, PROT_READ | PROT_WRITE | PROT_EXEC,
                MAP_PRIVATE | MAP_ANONYMOUS | MAP_32BIT, -1, 0);
        enforce(memory !is MAP_FAILED,
                "mmap for Localization Proc2 call relay failed");

        auto code = cast(ubyte*) memory;
        auto target = cast(size_t) callback;
        code[0 .. 10] = [0x48, 0xb8,
            cast(ubyte)(target >> 0), cast(ubyte)(target >> 8),
            cast(ubyte)(target >> 16), cast(ubyte)(target >> 24),
            cast(ubyte)(target >> 32), cast(ubyte)(target >> 40),
            cast(ubyte)(target >> 48), cast(ubyte)(target >> 56)];
        code[10 .. 12] = [0xff, 0xe0];
        return memory;
    }

    DllError localizationProc2V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionLocalizationProc2V137Injector = true;
            return e;
        }
        // CCombat::GetName, from the SPACE reference that loads
        // the leading space for the province name (VA 0xf05be2)
        // through the operator delete of the temporary's
        // cleanup (call at VA 0xf05c1e). Inside the region: the
        // string constructor call at +15, operator+=(const
        // CString&) at +28, the operator+=(CString&&) call to
        // replace at +41 and operator delete at +60. Unique in
        // the v1.37.5 binary (verified against the file: one
        // hit).
        BytePattern.tempInstance().findPattern(
                "48 8B 35 ? ? ? ? 48 8D 7C 24 08 48 89 E2 "
                ~ "E8 ? ? ? ? 48 8D 7C 24 08 48 89 DE "
                ~ "E8 ? ? ? ? 48 8D 74 24 08 4C 89 F7 "
                ~ "E8 ? ? ? ? 48 8D 44 24 18 48 8B 78 F0 "
                ~ "48 39 C7 74 05 E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "Battle name reversal (v1.37.5)"))
        {
            e.unmatchdLocalizationProc2V137Injector = true;
            return e;
        }
        const funcAddress = BytePattern.tempInstance().getFirst().address;
        localizationProc2V137CStringCtor = cast(GameCStringCtorFn) callTarget(
                funcAddress + 15);
        localizationProc2V137Append = cast(GameCStringAppendFn) callTarget(
                funcAddress + 28);
        localizationProc2V137OriginalAppend = cast(
                GameCStringAppendRvalueFn) callTarget(funcAddress + 41);
        localizationProc2V137OperatorDelete = cast(
                GameOperatorDeleteFn) callTarget(funcAddress + 60);

        auto callSite = cast(void*)(funcAddress + 41);
        auto relay = makeCallRelay(callSite,
                cast(void*)&localizationProc2V137Replace);
        if (!fitsRel32(callSite, relay))
        {
            e.unmatchdLocalizationProc2V137Injector = true;
            return e;
        }
        patch_memory(callSite, makeCall(callSite, relay));
        log(LogLevel.info,
                "[DIAGNOSTIC] Localization Proc2 v1.37.5 hook installed");
        return e;
    }

    // ---- Proc5: monarch name order swap ----

    private enum size_t MaxFullNameBytes = 4096;

    // The game's own string functions, derived at install time
    // from the call sites inside CMonarch::GetFullName (see the
    // injector below): the CString(const char*) constructor,
    // CString's operator+=(const CString&), the original
    // operator+=(CString&&) and operator delete.
    private alias GameCStringCtorCStrFn = extern (C) void* function(
            void* self, const(char)* text);

    private __gshared GameCStringCtorCStrFn localizationProc5V137CStringCtor;
    private __gshared GameCStringAppendFn localizationProc5V137Append;
    private __gshared GameCStringAppendRvalueFn localizationProc5V137OriginalAppend;
    private __gshared GameOperatorDeleteFn localizationProc5V137OperatorDelete;

    /// Replacement for the CString::operator+=(CString&&) call
    /// that joins the surname in CMonarch::GetFullName, with
    /// the same signature: when the local string (" " +
    /// surname) carries the 0xBF swap marker, store the
    /// surname without the space and the marker, followed by
    /// the result's current text (the first name), into the
    /// result, and return the result. The local is only read,
    /// never moved from: the game destroys it right after the
    /// call, exactly as it would after the original
    /// operator+=. Without the marker, the original
    /// operator+= runs unchanged.
    extern (C) void* localizationProc5V137Replace(void* result,
            void* temporary)
    {
        if (result is null || temporary is null)
            return localizationProc5V137OriginalAppend(result, temporary);
        auto tempData = *cast(const(char)**) temporary;
        const tempLength = *cast(size_t*)(temporary + 8);
        auto resultData = *cast(const(char)**) result;
        const resultLength = *cast(size_t*)(result + 8);
        if (tempData is null || resultData is null
                || tempLength > MaxFullNameBytes
                || resultLength > MaxFullNameBytes
                || !hasSurnameSwapMarker(
                    cast(const(ubyte)[]) tempData[0 .. tempLength]))
            return localizationProc5V137OriginalAppend(result, temporary);

        auto combined = buildFullNameSwapped(
                cast(const(ubyte)[]) tempData[0 .. tempLength],
                cast(const(ubyte)[]) resultData[0 .. resultLength]);

        // Build a fresh string holding the combined text with
        // the game's own constructor and operator+=, then move
        // it into the result object, in the same shape as the
        // proc2 replacement above. The combined bytes were
        // copied out above, so freeing the old buffer is safe.
        ubyte[32] builtStorage;
        auto built = cast(void*) builtStorage.ptr;
        localizationProc5V137CStringCtor(built, "");
        if (combined.length)
        {
            // A read-only view of the combined bytes in string
            // layout: operator+= reads only the data pointer
            // and the length of its argument (the same property
            // the proc2 replacement relies on).
            ubyte[32] viewStorage;
            auto view = cast(void*) viewStorage.ptr;
            *cast(void**) view = cast(void*) combined.ptr;
            *cast(size_t*)(view + 8) = combined.length;
            *cast(size_t*)(view + 16) = combined.length;
            localizationProc5V137Append(built, view);
        }
        if (resultData != result + 0x10)
            localizationProc5V137OperatorDelete(cast(void*) resultData);
        memcpy(result, builtStorage.ptr, builtStorage.length);
        if (*cast(void**) result == built + 0x10)
            *cast(void**) result = result + 0x10;
        return result;
    }

    DllError localizationProc5V137Injector(EU4Ver eu4Version)
    {
        DllError e;
        if (eu4Version != EU4Ver.v1_37_5)
        {
            e.versionLocalizationProc5V137Injector = true;
            return e;
        }
        // CMonarch::GetFullName, from the CDynasty load that
        // starts the surname join (VA 0x1688aef) through the
        // operator delete of the local string's cleanup (call
        // at VA 0x1688b28). Inside the region: the CString
        // constructor call at +12, operator+=(const CString&)
        // at +27, the operator+=(CString&&) call to replace at
        // +38 and operator delete at +57. Unique in the
        // v1.37.5 binary (verified against the file: one hit).
        BytePattern.tempInstance().findPattern(
                "4C 8B 73 60 48 89 E7 BE B6 7C 8B 02 "
                ~ "E8 ? ? ? ? 49 83 C6 08 48 89 E7 4C 89 F6 "
                ~ "E8 ? ? ? ? 48 89 E6 4C 89 FF E8 ? ? ? ? "
                ~ "48 8D 44 24 10 48 8B 78 F0 48 39 C7 74 05 "
                ~ "E8 ? ? ? ?");
        if (!BytePattern.tempInstance().hasSize(1,
                "Name order swap (v1.37.5)"))
        {
            e.unmatchdLocalizationProc5V137Injector = true;
            return e;
        }
        const funcAddress = BytePattern.tempInstance().getFirst().address;
        localizationProc5V137CStringCtor = cast(
                GameCStringCtorCStrFn) callTarget(funcAddress + 12);
        localizationProc5V137Append = cast(GameCStringAppendFn) callTarget(
                funcAddress + 27);
        localizationProc5V137OriginalAppend = cast(
                GameCStringAppendRvalueFn) callTarget(funcAddress + 38);
        localizationProc5V137OperatorDelete = cast(
                GameOperatorDeleteFn) callTarget(funcAddress + 57);

        auto callSite = cast(void*)(funcAddress + 38);
        auto relay = makeCallRelay(callSite,
                cast(void*)&localizationProc5V137Replace);
        if (!fitsRel32(callSite, relay))
        {
            e.unmatchdLocalizationProc5V137Injector = true;
            return e;
        }
        patch_memory(callSite, makeCall(callSite, relay));
        log(LogLevel.info,
                "[DIAGNOSTIC] Localization Proc5 v1.37.5 hook installed");
        return e;
    }

    /// Install the Localization v1.37.5 hooks (proc8, proc2
    /// and proc5). A pattern that does not match flags the
    /// DllError and installs nothing for that proc. Failures
    /// are logged, not fatal, in the same shape as the other
    /// v1.37.5-only initialisers called from dllmain. Proc2 is
    /// on by default; EU4DLL_REVERSE_BATTLE_NAME=0 skips it.
    void initLocalizationV137(EU4Ver eu4Version)
    {
        if (eu4Version != EU4Ver.v1_37_5)
            return;
        localizationProc8V137CallAddress = cast(
                size_t)&localizationProc8V137Call;

        string failed;
        const proc8Result = localizationProc8V137Injector(eu4Version);
        if (proc8Result.unmatchdLocalizationProc8V137Injector
                || proc8Result.versionLocalizationProc8V137Injector)
            failed = "Proc8";

        if (battleNameReverseEnabled(environment.get(
                "EU4DLL_REVERSE_BATTLE_NAME")))
        {
            const proc2Result = localizationProc2V137Injector(eu4Version);
            if (proc2Result.unmatchdLocalizationProc2V137Injector
                    || proc2Result.versionLocalizationProc2V137Injector)
                failed = failed.length ? failed ~ ", Proc2" : "Proc2";
        }
        else
        {
            log(LogLevel.info,
                    "[DIAGNOSTIC] EU4DLL_REVERSE_BATTLE_NAME=0; "
                    ~ "skipping Localization Proc2 v1.37.5 hook");
        }

        const proc5Result = localizationProc5V137Injector(eu4Version);
        if (proc5Result.unmatchdLocalizationProc5V137Injector
                || proc5Result.versionLocalizationProc5V137Injector)
            failed = failed.length ? failed ~ ", Proc5" : "Proc5";

        if (failed.length)
        {
            log(LogLevel.error,
                    "[DIAGNOSTIC] Localization v1.37.5 hooks not installed: "
                    ~ failed);
        }
        else
        {
            log(LogLevel.info,
                    "[DIAGNOSTIC] Localization v1.37.5 hooks [OK]");
        }
    }
}
