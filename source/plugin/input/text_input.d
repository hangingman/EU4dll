module plugin.input.text_input;

// Port of upstream Plugin64 Input Proc1 (input.cpp
// inputProc1Injector, v1_37_0_0 case; input_asm.asm
// inputProc1V137) to the Linux v1.37.5 binary: text typed into
// the game's input fields is converted from UTF-8 to the game's
// escaped text form before it reaches the edit box.
//
// The vanilla Linux code in CSdlEvents::HandlePdxEvents
// (VA 0x1ff50b0) decodes an SDL_TEXTINPUT event's text by hand:
// a lead byte below 0x80 is the character itself, a 2-byte lead
// (up to 0xDF) is combined with the next byte, and a lead byte
// at or above 0xE0 falls into the xor %ebp,%ebp at VA 0x1ff55b0,
// which zeroes the character so the delivery block at
// VA 0x1ff55b2 drops it (test %bpl,%bpl / je). Every character
// that needs 3 or more UTF-8 bytes -- all of Japanese -- is
// therefore lost before it can be typed.
//
// Upstream's fix hooks the decode entry, and this port keeps
// its decision rule: when the text's second byte is nonzero the
// event carries more than a single 1-byte character, so the
// whole string is converted with the escape codec (the same
// conversion as plugin.localization.escape_codec, upstream's
// utf8ToEscapedStr3) and the resulting bytes are delivered one
// at a time through the game's own delivery path. A single
// 1-byte character keeps the original flow untouched.
//
// Linux site facts (all VAs in the v1.37.5 binary, verified
// against the file on 2026-11-29):
// - Hook point VA 0x1ff52d7, right after the cmp $0x303,%eax
//   that selects SDL_TEXTINPUT. The 37-byte pattern used by the
//   injector occurs exactly once in the binary.
// - The 14-byte absolute jump written by makeJmp overwrites
//   exactly three whole instructions: mov 0x3c(%rsp),%bpl
//   (5 bytes), test %bpl,%bpl (3), jns +0x2cd (6). The hook
//   replays the first one on the single-byte path.
// - At the site RSP % 16 == 0 (6 pushes + sub $0xc8 from an
//   8-misaligned entry, the same shape plugin.map_view
//   documents), R13 = CPdxEventHandler*, R15 = CKeyBoard*
//   (3rd argument), and the SDL_Event copy sits at RSP+0x30
//   with its text field at RSP+0x3C.
// - The original delivery block (VA 0x1ff55b2) first calls
//   CKeyBoard vtable +0x28 with (0x303, dword at RSP+0x44, 0),
//   then builds a CTextInputEvent(char) at RSP+0x10
//   (ctor VA 0x1fec6b0), wraps it in a CInputEvent at RSP+0x70
//   (ctor VA 0x1feb904), dispatches through the handler's
//   vtable +0x20, and destroys the CInputEvent
//   (dtor VA 0x1feba14). The conversion path below repeats
//   that sequence once per escaped byte, including the
//   keyboard call (once per event, as in the original). The
//   original never destroys the CTextInputEvent, so neither
//   does this port.
// - Resume addresses are computed relative to the pattern hit:
//   +0x2DB is the delivery block (VA 0x1ff55b2) for the
//   single-byte path, +0x32A is the next SDL_PollEvent loop
//   head (VA 0x1ff5601) after a converted delivery.
//
// Conversion edge cases: a code point the escape codec cannot
// represent (above the BMP) is skipped, and invalid UTF-8
// stops the conversion at that point; the rest of the string
// is dropped, which is still no worse than the original code
// dropping every 3-byte character. The final check -- typing
// Japanese into an input field in the GUI and seeing it land
// as escaped text -- has NOT been done yet; what is verified
// here is the pattern, the build, and the unit tests.

import plugin.constant : EU4Ver, RunOptions;
import plugin.input : DllError;
import plugin.localization.escape_codec : encodeCodePoint;

/// Encode a UTF-8 string into escaped-text bytes in outBuffer
/// and return the number of bytes written. Unrepresentable
/// code points (above the BMP) are skipped; invalid UTF-8
/// stops the conversion at that point. Pure.
size_t encodeInputText(const(char)[] text, ubyte[] outBuffer)
{
    import std.utf : decode, UTFException;

    size_t written = 0;
    size_t index = 0;
    while (index < text.length)
    {
        dchar cp;
        try
        {
            cp = decode(text, index);
        }
        catch (UTFException)
        {
            break;
        }
        ubyte[] piece;
        if (!encodeCodePoint(cp, piece))
            continue;
        if (written + piece.length > outBuffer.length)
            break;
        outBuffer[written .. written + piece.length] = piece[];
        written += piece.length;
    }
    return written;
}

unittest
{
    ubyte[128] buffer;

    // Plain ASCII passes through byte for byte.
    assert(encodeInputText("abc", buffer[]) == 3);
    assert(buffer[0 .. 3] == cast(ubyte[]) "abc");

    // Two 3-byte characters become two 3-byte escape sequences
    // (same fixed vectors as plugin.localization.escape_codec).
    assert(encodeInputText("戻る", buffer[]) == 6);
    assert(buffer[0 .. 6] == cast(ubyte[])[0x11, 0x49, 0x62, 0x10, 0x8B, 0x30]);

    // Mixed ASCII + Japanese (a single SDL_TEXTINPUT string):
    // the ASCII byte stays, the Japanese character is escaped
    // (U+3042: neither byte problematic -> 0x10).
    assert(encodeInputText("aあ", buffer[]) == 4);
    assert(buffer[0 .. 4] == cast(ubyte[]) "a" ~ cast(ubyte[])[0x10, 0x42, 0x30]);

    // A 2-byte character in the single-byte range of the codec
    // stays one byte (U+00E9, as the original decode produced).
    assert(encodeInputText("é", buffer[]) == 1);
    assert(buffer[0] == 0xE9);

    // Above-BMP code points are skipped, the rest still lands.
    assert(encodeInputText("😀a", buffer[]) == 1);
    assert(buffer[0] == 'a');

    // Truncated UTF-8 stops the conversion with no output.
    assert(encodeInputText(cast(string) "\xE6\x88", buffer[]) == 0);
}

version (linux)
{
    import std.logger;
    import plugin.byte_pattern;
    import plugin.patcher.patcher : PatchManager, makeJmp;

    // __gshared is required: a plain (TLS) global makes the
    // compiler emit a __tls_get_addr prologue in front of the
    // naked asm, which destroys the game's registers before
    // the hook body runs (the same reason plugin.map_view
    // marks its v1.37.5 globals __gshared).
    __gshared size_t inputProc1V137ResumeOriginalAddress;
    __gshared size_t inputProc1V137NextEventAddress;
    __gshared size_t inputProc1V137DeliverFunctionAddress;
    __gshared size_t inputProc1V137TextInputEventCtorAddress;
    __gshared size_t inputProc1V137InputEventCtorAddress;
    __gshared size_t inputProc1V137InputEventDtorAddress;

    private alias TextInputEventCtorFn = extern(C) void function(void* self, char ch);
    private alias InputEventCtorFn = extern(C) void function(void* self, const(void)* textEvent);
    private alias InputEventDtorFn = extern(C) void function(void* self);
    private alias EventDispatchFn = extern(C) void function(void* self, void* event);
    private alias KeyBoardSyncFn = extern(C) void function(void* self, int eventType, int keyCode, int unused_);

    // Called from the naked hook on the conversion path.
    // text points into the SDL_Event copy (frameRsp + 0x3C),
    // handler is the game's CPdxEventHandler* (R13 at the
    // site), keyboard its CKeyBoard* (R15), and frameRsp is
    // the game's RSP at the hook site, so the event objects
    // are built in the same stack slots the original uses
    // (RSP+0x10 and RSP+0x70).
    private extern(C) void deliverEscapedInputText(const(char)* text,
            void* handler, void* keyboard, void* frameRsp)
    {
        // The CKeyBoard call the original performs at the
        // delivery block for every SDL_TEXTINPUT event:
        // vtable +0x28 with (0x303, dword at frame+0x44, 0).
        auto keyboardVtable = *cast(void**) keyboard;
        auto syncFn = cast(KeyBoardSyncFn) *(cast(void**) keyboardVtable + 5);
        syncFn(keyboard, 0x303, *cast(int*)(frameRsp + 0x44), 0);

        // The SDL text field is 32 bytes, NUL-terminated.
        char[32] textBuffer;
        size_t length = 0;
        while (length < textBuffer.length && text[length] != '\0')
        {
            textBuffer[length] = text[length];
            length++;
        }

        ubyte[128] escaped;
        const escapedLength = encodeInputText(textBuffer[0 .. length], escaped[]);

        foreach (b; escaped[0 .. escapedLength])
        {
            auto textEvent = frameRsp + 0x10;
            (cast(TextInputEventCtorFn) inputProc1V137TextInputEventCtorAddress)(
                    textEvent, cast(char) b);
            auto inputEvent = frameRsp + 0x70;
            (cast(InputEventCtorFn) inputProc1V137InputEventCtorAddress)(
                    inputEvent, textEvent);
            auto handlerVtable = *cast(void**) handler;
            auto dispatch = cast(EventDispatchFn) *(cast(void**) handlerVtable + 4);
            dispatch(handler, inputEvent);
            (cast(InputEventDtorFn) inputProc1V137InputEventDtorAddress)(inputEvent);
        }
    }

    // Mid-function hook at the SDL_TEXTINPUT decode site.
    // Entry state is the game's: all registers as the original
    // code left them, RSP = the function frame described in
    // the module comment. The second text byte decides, as in
    // upstream (cmp ah,0 / jnz): zero means a single 1-byte
    // character, which replays the overwritten mov and resumes
    // the original decode at its delivery block; nonzero takes
    // the conversion path, which preserves the callee-saved
    // registers around the D call (RSP % 16 == 0 at the site,
    // and the six pushes keep it 0, so the call is ABI-aligned)
    // and then continues at the next-event loop head.
    void inputProc1V137TextInputHook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                cmp byte ptr [RSP + 0x3D], 0;
                jne JMP_CONVERT;
                mov BPL, byte ptr [RSP + 0x3C];
                lea R11, [inputProc1V137ResumeOriginalAddress];
                jmp qword ptr [R11];
            JMP_CONVERT:
                push RBX;
                push RBP;
                push R12;
                push R13;
                push R14;
                push R15;
                lea RDI, [RSP + 0x30 + 0x3C];
                mov RSI, R13;
                mov RDX, R15;
                lea RCX, [RSP + 0x30];
                lea R11, [inputProc1V137DeliverFunctionAddress];
                mov R11, qword ptr [R11];
                call R11;
                pop R15;
                pop R14;
                pop R13;
                pop R12;
                pop RBP;
                pop RBX;
                lea R11, [inputProc1V137NextEventAddress];
                jmp qword ptr [R11];
            }
        }
    }

    DllError inputProc1V137Injector(RunOptions options)
    {
        DllError e;

        switch (options.eu4Version)
        {
        case EU4Ver.v1_37_5:
        {
            // CSdlEvents::HandlePdxEvents, SDL_TEXTINPUT decode
            // from VA 0x1ff52d7; unique in the v1.37.5 binary.
            BytePattern.tempInstance().findPattern(
                    "40 8A 6C 24 3C 40 84 ED 0F 89 CD 02 00 00 40 80 FD DF 0F 87 C1 02 00 00 8A 44 24 3D 24 3F 40 C0 E5 06 40 08 C5");
            if (BytePattern.tempInstance().hasSize(1,
                    "入力した文字をutf8からエスケープ列へ変換する（Linux v1.37.5）"))
            {
                size_t address = BytePattern.tempInstance().getFirst().address;

                // All targets are fixed offsets from the hook
                // site inside the same binary (VAs in the
                // module comment).
                inputProc1V137ResumeOriginalAddress = address + (0x1FF55B2 - 0x1FF52D7);
                inputProc1V137NextEventAddress = address + (0x1FF5601 - 0x1FF52D7);
                inputProc1V137TextInputEventCtorAddress = address - (0x1FF52D7 - 0x1FEC6B0);
                inputProc1V137InputEventCtorAddress = address - (0x1FF52D7 - 0x1FEB904);
                inputProc1V137InputEventDtorAddress = address - (0x1FF52D7 - 0x1FEBA14);
                inputProc1V137DeliverFunctionAddress = cast(size_t) &deliverEscapedInputText;

                PatchManager.instance().addPatch(cast(void*) address,
                        makeJmp(cast(void*) address,
                            cast(void*) &inputProc1V137TextInputHook));
                std.logger.info("JMP for inputProc1V137Injector created.");
            }
            else
            {
                e.unmatchdInputProc1V137Injector = true;
            }
            break;
        }
        default:
        {
            e.versionInputProc1V137Injector = true;
            break;
        }
        }

        return e;
    }

    /// Dedicated init for this port only: the existing
    /// plugin.input.entry init runs the old-generation proc1-12
    /// injectors, which are a different set of hooks and must
    /// not be enabled by this change.
    DllError initInputTextInput(EU4Ver eu4Version)
    {
        DllError result;
        RunOptions options;
        options.eu4Version = eu4Version;

        result = result | inputProc1V137Injector(options);

        return result;
    }
}
else
{
    DllError initInputTextInput(EU4Ver eu4Version)
    {
        return DllError.init;
    }
}
