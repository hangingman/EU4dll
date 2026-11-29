module plugin.tooltip_and_button.v137;

// TooltipAndButton proc6 for Linux v1.37.5 (Issue #19).
//
// Upstream tooltipAndButtonProc6Injector rewrites the trailing
// space of the hard-coded string "\xA7R- " (bytes A7 52 2D 20)
// into a no-break space (0xA0), so a tooltip does not break the
// line right after the minus sign. It is a one-byte data patch,
// not a hook.
//
// The upstream pattern "A7 52 2D 20 00 00 00 00" relies on the
// zero padding that follows the string in the Windows binary.
// In the Linux binary the same string (VA 0x25f46d5, between the
// localisation keys around it) is packed directly against the
// next string, so the trailing zeros are absent. Measured: the
// 8-byte pattern has 0 hits in the Linux binary, while the
// 5-byte pattern "A7 52 2D 20 00" (the string plus its NUL
// terminator) has exactly 1 hit.
//
// The old D translations (plugin.tooltip_and_button.proc4 /
// proc6) cover up to v1.33.3 and stay disabled, as with the
// other v1.37.5 ports. Only proc4 and proc6 are ported here;
// proc1 to proc3, proc5 and proc7 are separate items (the
// rest were found unnecessary on Linux: the glyph fetches
// they guard are already decoded by the MainText hooks).

import std.stdio;
import plugin.byte_pattern;
import plugin.constant;
import plugin.input; // For DllError
import plugin.patcher.patcher : PatchManager;
import plugin.main_text : s_lastCodePoint;

// TooltipAndButton proc4 for Linux v1.37.5 (Issue #19): the
// line-break judgment in the two wrap passes.
//
// In both CBitmapFont::FillVertexBuffer (VA 0x2055619) and
// CBitmapFont::RenderToTexture (VA 0x204f0f6), the game only
// compares the accumulated line width against the box limit
// at characters whose glyph field +6 is zero (spaces and the
// like): cmpw $0, glyph+6, and the width check is skipped
// otherwise. A space-free Japanese sentence therefore never
// triggers the check and runs past the box. Upstream proc4
// changes exactly this judgment: when the decoded character
// code is above 0xFF, the width check runs even if glyph+6
// is nonzero, so every Japanese character becomes a break
// opportunity and the game wraps by width.
//
// CBitmapFont::RenderToScreen (judgment at VA 0x2052239)
// has the same comparison in a word-based form. Its
// judgment A (the width check at VA 0x20523ca) is entered
// only at glyph+6 == 0 characters, and judgment B is
// skipped while the pText work buffer is empty, which
// stays the case until judgment A moves a word. A
// space-free Japanese sentence therefore never wraps there
// either. This is the pass the nation select screen's
// description text takes (it goes through neither
// CTextBuffer nor the two passes above). The third hook
// below adds the same condition, sending such characters
// to judgment A, whose per-character bookkeeping matches
// the spaced-text case.
//
// The hooks below reproduce the original comparison and
// add that one condition. The decoded code point comes from
// s_lastCodePoint, which the MainText fetch hooks of the
// passes (FillVertexBuffer site A, RenderToTexture site 1,
// RenderToScreen site 1) now store on every fetch; the
// judgment immediately follows the fetch in the same loop
// iteration, so the value is always the current
// character's. Only R11 is used as scratch (dead at all
// sites: the fetch hooks already use it as scratch), and
// no continuation reads the flags the comparisons leave
// behind (verified by disassembly).
private __gshared size_t tooltipProc4FillVertexCheckAddress;
private __gshared size_t tooltipProc4FillVertexSkipAddress;
private __gshared size_t tooltipProc4RenderToTextureCheckAddress;
private __gshared size_t tooltipProc4RenderToTextureFallAddress;
private __gshared size_t tooltipProc4RenderToScreenCheckAddress;
private __gshared size_t tooltipProc4RenderToScreenFallAddress;

extern (C)
{
    // FillVertexBuffer: entry at the cmpw, R15 = glyph.
    // The patch is 18 bytes (the absolute jump PatchManager
    // writes needs 14), so it also covers the movss that
    // starts the check block; the check path below reproduces
    // that movss and continues at VA 0x205562b. Skip
    // continuation is the jne target (VA 0x20559d0, the loop
    // tail). Both routes into the judgment (the kerning block
    // and the je/jge at VA 0x20555b4 / 0x20555c4) land exactly
    // on the patch start, and no branch targets the patch
    // interior (verified by disassembly).
    void tooltipAndButtonProc4FillVertexV137_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                cmp word ptr [R15 + 6], 0;
                jz JMP_CHECK;
                cmp dword ptr [s_lastCodePoint], 0xFF;
                ja JMP_CHECK;
                lea R11, [tooltipProc4FillVertexSkipAddress];
                jmp qword ptr [R11];
            JMP_CHECK:
                movss XMM0, dword ptr [RSP + 4];
                lea R11, [tooltipProc4FillVertexCheckAddress];
                jmp qword ptr [R11];
            }
        }
    }

    // RenderToTexture: entry at the cmpw, RBP = glyph.
    // Check continuation is the je target (VA 0x204f10a).
    // The patch is 15 bytes (the absolute jump needs 14), so
    // it also covers the mov that loads the flag byte into
    // BPL on the fall-through path; the fall path below
    // reproduces that mov and continues at the jmp right
    // after it (VA 0x204f105). Both routes into the judgment
    // land exactly on the patch start and no branch targets
    // the patch interior (verified by disassembly).
    void tooltipAndButtonProc4RenderToTextureV137_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                cmp word ptr [RBP + 6], 0;
                jz JMP_CHECK;
                cmp dword ptr [s_lastCodePoint], 0xFF;
                ja JMP_CHECK;
                mov BPL, byte ptr [RSP + 0x2900];
                lea R11, [tooltipProc4RenderToTextureFallAddress];
                jmp qword ptr [R11];
            JMP_CHECK:
                lea R11, [tooltipProc4RenderToTextureCheckAddress];
                jmp qword ptr [R11];
            }
        }
    }

    // RenderToScreen: entry at the cmpw, RBP = glyph.
    // Check continuation is the je target (VA 0x20523ca,
    // judgment A). The patch is 18 bytes (the absolute jump
    // needs 14), so it also covers the cmpb that gates
    // judgment B on the pText work buffer (VA 0x333d450)
    // being non-empty. The fall path below reproduces that
    // cmpb (loaded via R11, as the original is RIP-relative)
    // and continues at the je right after the patch
    // (VA 0x205224b), which consumes the reproduced flags;
    // lea and jmp do not modify flags, so judgment B keeps
    // its original gating. R11 is dead in the whole
    // function: the original RenderToScreen code does not
    // reference R11 anywhere (verified by disassembly), and
    // judgment A runs its own ucomiss before branching, so
    // it does not read the flags the cmpw leaves behind.
    // Both routes into the judgment (the je at VA 0x20521b9
    // and the fall-through at VA 0x2052234) land exactly on
    // the patch start, and no branch targets the patch
    // interior (verified by disassembly).
    void tooltipAndButtonProc4RenderToScreenV137_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                cmp word ptr [RBP + 6], 0;
                jz JMP_CHECK;
                cmp dword ptr [s_lastCodePoint], 0xFF;
                ja JMP_CHECK;
                mov R11, 0x333d450;
                cmp byte ptr [R11], 0;
                lea R11, [tooltipProc4RenderToScreenFallAddress];
                jmp qword ptr [R11];
            JMP_CHECK:
                lea R11, [tooltipProc4RenderToScreenCheckAddress];
                jmp qword ptr [R11];
            }
        }
    }
}

DllError initTooltipAndButtonV137(EU4Ver eu4Version)
{
    DllError e;
    if (eu4Version != EU4Ver.v1_37_5)
        return e;

    BytePattern.tempInstance().findPattern("A7 52 2D 20 00");
    if (BytePattern.tempInstance().hasSize(1, "空白をノーブレークスペースに変換 (v1.37.5)"))
    {
        PatchManager.instance().addPatch(
            cast(void*)(BytePattern.tempInstance().getFirst().address + 3),
            cast(ubyte[])[0xA0]);
        writeln("WriteMemory for tooltipAndButtonProc6Injector (v1.37.5) called.");
    }
    else
    {
        e.unmatchdTooltipAndButtonProc6Injector = true;
    }

    // proc4: both wrap passes share the one upstream injector
    // and its error field; a miss on either site flags it.
    bool proc4Matched = true;

    // FillVertexBuffer: the pattern starts at the mov that
    // restores the string pointer just before the judgment;
    // the patch covers the cmpw, the jne and the following
    // movss (18 bytes), so the check continuation is after
    // the movss the hook reproduces.
    BytePattern.tempInstance().findPattern("48 8B 6C 24 58 66 41 83 7F 06 00 0F 85 AB 03 00 00");
    if (BytePattern.tempInstance().hasSize(1, "処理ループ１の改行処理 (v1.37.5 FillVertexBuffer)"))
    {
        size_t address = BytePattern.tempInstance().getFirst().address + 5;
        tooltipProc4FillVertexCheckAddress = address + 18;
        tooltipProc4FillVertexSkipAddress = address + 12
            + *cast(int*)(address + 8);
        PatchManager.instance().addJmpPatch(cast(void*) address,
            cast(void*) &tooltipAndButtonProc4FillVertexV137_hook, 18);
        writeln("JMP for tooltipAndButtonProc4Injector (v1.37.5 FillVertexBuffer) created.");
    }
    else
    {
        proc4Matched = false;
    }

    // RenderToTexture: the pattern starts at the two movss
    // that store the accumulators just before the judgment;
    // the patch covers the cmpw, the je and the following
    // mov (15 bytes), so the fall continuation is after the
    // mov the hook reproduces.
    BytePattern.tempInstance().findPattern("F3 0F 10 44 24 04 F3 0F 11 44 24 08 66 83 7D 06 00 74 0D");
    if (BytePattern.tempInstance().hasSize(1, "処理ループ１の改行処理 (v1.37.5 RenderToTexture)"))
    {
        size_t address = BytePattern.tempInstance().getFirst().address + 12;
        tooltipProc4RenderToTextureFallAddress = address + 15;
        tooltipProc4RenderToTextureCheckAddress = address + 7
            + *cast(byte*)(address + 6);
        PatchManager.instance().addJmpPatch(cast(void*) address,
            cast(void*) &tooltipAndButtonProc4RenderToTextureV137_hook, 15);
        writeln("JMP for tooltipAndButtonProc4Injector (v1.37.5 RenderToTexture) created.");
    }
    else
    {
        proc4Matched = false;
    }

    // RenderToScreen: the pattern starts at the mov that
    // restores the index just before the judgment; the patch
    // covers the cmpw, the je and the following cmpb
    // (18 bytes), so the fall continuation is the je right
    // after the cmpb, which consumes the flags of the cmpb
    // the hook reproduces.
    BytePattern.tempInstance().findPattern("44 8B 7C 24 2C 66 83 7D 06 00 0F 84 86 01 00 00 80 3D");
    if (BytePattern.tempInstance().hasSize(1, "処理ループ１の改行処理 (v1.37.5 RenderToScreen)"))
    {
        size_t address = BytePattern.tempInstance().getFirst().address + 5;
        tooltipProc4RenderToScreenFallAddress = address + 18;
        tooltipProc4RenderToScreenCheckAddress = address + 11
            + *cast(int*)(address + 7);
        PatchManager.instance().addJmpPatch(cast(void*) address,
            cast(void*) &tooltipAndButtonProc4RenderToScreenV137_hook, 18);
        writeln("JMP for tooltipAndButtonProc4Injector (v1.37.5 RenderToScreen) created.");
    }
    else
    {
        proc4Matched = false;
    }

    if (!proc4Matched)
    {
        e.unmatchdTooltipAndButtonProc4Injector = true;
    }

    return e;
}
