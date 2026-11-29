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
// The old D translation (plugin.tooltip_and_button.proc6)
// covers up to v1.33.3 and stays disabled, as with the other
// v1.37.5 ports. Only proc6 is ported here; proc1 to proc5 and
// proc7 are separate items.

import std.stdio;
import plugin.byte_pattern;
import plugin.constant;
import plugin.input; // For DllError
import plugin.patcher.patcher : PatchManager;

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

    return e;
}
