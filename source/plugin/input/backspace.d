module plugin.input.backspace;

// ---------------------------------------------------------------------
// Linux v1.37.5 port of upstream Plugin64's inputProc2
// ("バックスペース処理の修正"): when the character just before the
// cursor is a 3-byte escape sequence, one backspace must delete the
// whole sequence, so the delete dispatch in
// CTextBuffer::HandleKeyEvent is repeated 3 times instead of once.
//
// This is a new injector, separate from plugin.input.entry's init:
// the D input module's proc1..12 are the older generation's input
// field hooks and none of them is this fix, so Input.init stays
// disabled and only this injector is wired into dllmain.
//
// Hook site (all addresses measured on the v1.37.5 Linux binary):
// the delete dispatch at the end of the plain-backspace branch of
// CTextBuffer::HandleKeyEvent (function VA 0x20d568c):
//
//   0x20d58cb: test bpl, bpl
//   0x20d58ce: je   +8                  -> EnterBackspace
//   0x20d58d0: call [rax+0x148]         EnterDelete
//   0x20d58d6: jmp  +6
//   0x20d58d8: call [rax+0x140]         EnterBackspace
//   0x20d58de: (continuation)
//
// The 19-byte pattern over these five instructions is unique in
// the binary (one hit at file offset 0x1cd58cb). The patch is a
// 19-byte absolute JMP (addJmpPatch) and the hook replays the
// dispatch itself, with the repetition added. At the site RDI is
// the CTextBuffer, RAX is its vtable, R12 is the CTextBuffer too,
// and RSP % 16 == 0 (5 pushes + sub 0x20 from the call entry), so
// the hook can call the virtual functions directly after pushing
// exactly two registers.
//
// Which slot runs is decided by BPL, and BPL's meaning was pinned
// down from the branch that computes it (0x20d5717-0x20d5756): a
// temporary CString is constructed from the string literal at VA
// 0x285c6f2, whose first byte is NUL, i.e. the empty string, and
// BPL is set to (the std::string member at this+0x70 != ""). The
// only zero-setting path (0x20d58af) is taken when the lengths are
// equal and zero. So BPL == 0 exactly when the +0x70 string is
// empty, which is the same predicate as upstream v1.37's
// `cmp qword ptr [rdi+0x80], 0` (the MSVC std::string at +0x70
// keeps its size at +0x80). BPL == 0 selects [rax+0x140]
// (EnterBackspace, body VA 0x20d8210), BPL != 0 selects
// [rax+0x148] (EnterDelete, body VA 0x20d8480). The hook keeps
// the BPL value from the hook point for all repetitions: it is
// the value the original dispatch would have used, and RBP is
// callee-saved so it survives the virtual calls. (Upstream v1.37
// re-reads the string size on every repetition; here the value
// is fixed instead, matching the intent that one backspace
// repeats the dispatch that was originally selected. On this
// dispatch path the two forms agree anyway: the +0x70 reset
// inside EnterBackspace at 0x20d823b sits in the selection
// branch, which this path has already excluded.)
//
// Cursor and text layout (Linux CTextBuffer, proven from the
// game code): the text CString is at this+0x30 (data pointer at
// +0x30, size at +0x38, the layout CString::GetSize/GetTextAsRows
// use). The cursor CCursorPosition is at this+0x54 as two ushorts:
// column (byte offset within the row) at +0x54, row at +0x56.
// EnterBackspace itself (0x20d8290) passes them to
// CTextBuffer::GetCursorPositionInString(int, int)
// (VA 0x20d55d2) as (row from +0x56, column from +0x54) and calls
// DeletePosition(result - 1), so the hook obtains the cursor byte
// position through the same function, at hook address - 0x2F9.
// GetCursorPositionInString clamps its result to the text size,
// so with position >= 3 the byte at position - 3 is in bounds.
// ---------------------------------------------------------------------

import std.stdio;
import plugin.byte_pattern;
import plugin.constant;
import plugin.input; // DllErrorを使用するためインポート
import plugin.patcher.patcher : PatchManager; // PatchManager.addJmpPatchを使用するためにインポート

enum ESCAPE_SEQ_1 = 0x10;
enum ESCAPE_SEQ_2 = 0x11;
enum ESCAPE_SEQ_3 = 0x12;
enum ESCAPE_SEQ_4 = 0x13;

/// True for the four escape lead bytes: each starts a 3-byte
/// escape sequence in the stored text.
bool isEscapeLeadByte(ubyte b)
{
    return ESCAPE_SEQ_1 <= b && b <= ESCAPE_SEQ_4;
}

/// Number of extra delete calls the backspace dispatch must make
/// beyond the usual one: 2 when the character just before the
/// cursor is a complete 3-byte escape sequence (its lead byte
/// sits at cursorPosition - 3), 0 otherwise. Pure; the naked hook
/// below implements the same rule in assembly, with the cursor
/// byte position coming from the game's
/// GetCursorPositionInString, which clamps to the text size (so
/// the assembly form needs no separate bounds check).
size_t backspaceExtraCount(const(ubyte)[] text, long cursorPosition)
{
    if (cursorPosition < 3)
        return 0;
    const index = cast(size_t)(cursorPosition - 3);
    if (index >= text.length)
        return 0;
    return isEscapeLeadByte(text[index]) ? 2 : 0;
}

unittest
{
    assert(isEscapeLeadByte(0x10) && isEscapeLeadByte(0x13));
    assert(!isEscapeLeadByte(0x0F) && !isEscapeLeadByte(0x14));
    assert(!isEscapeLeadByte(0x41));

    // Plain ASCII: backspace always deletes a single byte.
    const ascii = cast(const(ubyte)[]) "hello";
    assert(backspaceExtraCount(ascii, 0) == 0);
    assert(backspaceExtraCount(ascii, 3) == 0);
    assert(backspaceExtraCount(ascii, 5) == 0);

    // One escaped character (3 bytes) followed by one ASCII byte:
    // a cursor right after the sequence deletes it whole, a
    // cursor after the ASCII byte deletes just that byte.
    const esc = cast(const(ubyte)[])[0x10, 0xAA, 0xBB, 0x78];
    assert(backspaceExtraCount(esc, 3) == 2);
    assert(backspaceExtraCount(esc, 4) == 0);
    // A cursor inside the sequence or before it deletes one byte.
    assert(backspaceExtraCount(esc, 1) == 0);
    assert(backspaceExtraCount(esc, 2) == 0);
    // Out-of-range positions never read past the text.
    assert(backspaceExtraCount(esc, 100) == 0);
    assert(backspaceExtraCount([], 3) == 0);
}

version (linux)
{
    // __gshared is required: a plain (TLS) global makes the
    // compiler emit a __tls_get_addr prologue in front of the
    // naked asm, which destroys the game's registers before the
    // hook body runs (same reason as plugin.map_view).
    __gshared size_t inputBackspaceV137ReturnAddress;
    __gshared size_t inputBackspaceGetCursorPosFuncAddress;

    // Backspace dispatch hook. On entry RDI = CTextBuffer,
    // RAX = its vtable, BPL = the dispatch flag described above,
    // R12 = CTextBuffer, RSP % 16 == 0. The hook computes the
    // cursor byte position, decides the extra count by the rule
    // in backspaceExtraCount, then performs the dispatch
    // (1 + extra) times and jumps back to the instruction after
    // the overwritten dispatch. RBX and R13 are saved because
    // the host function's epilogue expects their entry values;
    // RBP (BPL), R12 and R14 are never touched, and the virtual
    // callees preserve them by the ABI.
    void inputBackspaceV137_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                push      RBX;
                push      R13;
                mov       RBX, RDI;
                movzx     ESI, word ptr [RBX + 0x56];
                movzx     EDX, word ptr [RBX + 0x54];
                mov       RDI, RBX;
                lea       R11, [inputBackspaceGetCursorPosFuncAddress];
                mov       R11, qword ptr [R11];
                call      R11;
                xor       R13D, R13D;
                sub       EAX, 3;
                js        JMP_C;
                mov       RCX, qword ptr [RBX + 0x30];
                movzx     EDX, byte ptr [RCX + RAX];
                cmp       EDX, ESCAPE_SEQ_1;
                jz        JMP_B;
                cmp       EDX, ESCAPE_SEQ_2;
                jz        JMP_B;
                cmp       EDX, ESCAPE_SEQ_3;
                jz        JMP_B;
                cmp       EDX, ESCAPE_SEQ_4;
                jnz       JMP_C;
            JMP_B:
                mov       R13D, 2;
            JMP_C:
                mov       RAX, qword ptr [RBX];
                mov       RDI, RBX;
                test      BPL, BPL;
                jz        JMP_D;
                mov       R11, qword ptr [RAX + 0x148];
                call      R11;
                jmp       JMP_E;
            JMP_D:
                mov       R11, qword ptr [RAX + 0x140];
                call      R11;
            JMP_E:
                cmp       R13D, 0;
                jz        JMP_F;
                dec       R13D;
                jmp       JMP_C;
            JMP_F:
                pop       R13;
                pop       RBX;
                lea       R11, [inputBackspaceV137ReturnAddress];
                jmp       qword ptr [R11];
            }
        }
    }

    DllError InputBackspaceInjector(RunOptions options)
    {
        DllError e;

        switch (options.eu4Version)
        {
        case EU4Ver.v1_37_5:
        {
            // test    bpl, bpl
            // je      EnterBackspace
            // call    [rax+148h]  (EnterDelete)
            // jmp     +6
            // call    [rax+140h]  (EnterBackspace)
            BytePattern.tempInstance().findPattern("40 84 ED 74 08 FF 90 48 01 00 00 EB 06 FF 90 40 01 00 00");
            if (BytePattern.tempInstance().hasSize(1, "バックスペース処理の修正 (v1.37.5)"))
            {
                size_t address = BytePattern.tempInstance().getFirst().address;

                // The dispatch is 19 bytes of complete
                // instructions; the hook returns to the
                // instruction right after it.
                inputBackspaceV137ReturnAddress = address + 19;
                // CTextBuffer::GetCursorPositionInString(int, int)
                // sits 0x2F9 bytes before the dispatch in the
                // v1.37.5 binary (VA 0x20d55d2 vs 0x20d58cb).
                inputBackspaceGetCursorPosFuncAddress = address - 0x2F9;

                PatchManager.instance().addJmpPatch(cast(void*) address, cast(void*)&inputBackspaceV137_hook, 19);
                writeln("JMP for InputBackspaceInjector (v1.37.5) created.");
            }
            else
            {
                e.unmatchdInputBackspaceInjector = true;
            }
            break;
        }
        default:
        {
            e.versionInputBackspaceInjector = true;
            break;
        }
        }

        return e;
    }

    /// Dedicated init for this fix only: unlike
    /// plugin.input.entry's init it runs no other input injector.
    DllError initInputBackspace(EU4Ver eu4Version)
    {
        RunOptions options;
        options.eu4Version = eu4Version;
        return InputBackspaceInjector(options);
    }
}
else
{
    DllError initInputBackspace(EU4Ver eu4Version)
    {
        DllError e;
        e.versionInputBackspaceInjector = true;
        return e;
    }
}
