module plugin.list_field_adjustment_v137;

// 注意: naked asm内のメモリ参照は [symbol] と書くこと。[RIP + symbol] と書くと
// LDC 1.43以降では (%rip) が二重に生成されてアセンブルエラーになる。
// そのためビルドには LDC 1.43以降が必要（main_text.d と同じ）。

import std.stdio;
import plugin.byte_pattern;
import plugin.constant;
import plugin.input; // DllErrorを使用するためインポート
import plugin.patcher.patcher : PatchManager;

// ASMで定義されている定数
enum ESCAPE_SEQ_1 = 0x10;
enum ESCAPE_SEQ_4 = 0x13;

private __gshared size_t listFieldAdjustmentV137Site1ReturnAddress;
private __gshared size_t listFieldAdjustmentV137Site2ReturnAddress;

extern (C)
{
    // CBitmapFont::GetActualRealRequiredSizeActually の中の部分文字列コピー
    // （VA 0x205781b の CString::GetSubstring 呼び出し）の直前に入る。
    // 切り捨ての終端位置（deque の先頭要素）がエスケープ列（先行バイトと
    // 後続2バイトの合計3バイト）の途中を指していたら、その列の開始位置まで
    // 終端を戻す。終端が列の途中だと、壊れた文字列に "..." が付いて表示される。
    //
    // deque の要素は、エスケープ文字については開始位置ではなく開始位置+2に
    // なっている（グリフ取得のときに MainText のフックがループカウンタを
    // 2つ進めるため）。ここでは文字列を先頭から数え直して補正する。
    // ペイロードのバイトが先行バイトと同じ値になることがあるので、
    // 直前のバイトだけを見て判定はしない。
    void listFieldAdjustmentV137Site1_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                mov       ECX, dword ptr [RAX]; // 元の命令（終端位置 = deque の先頭要素）
                lea       RBX, [RSP + 0x80]; // 元の命令（一時 CString の置き場所）
                mov       RDI, RBX; // 元の命令
                mov       RSI, R12; // 元の命令（対象のテキスト）
                mov       R10, qword ptr [R12]; // テキストのデータ
                xor       R8, R8; // 走査位置 = 0
            SITE1_LOOP:
                cmp       R8, RCX;
                jae       SITE1_DONE; // 終端が境界に一致する場合はそのまま使う
                movzx     R9, byte ptr [R10 + R8];
                cmp       R9, ESCAPE_SEQ_1;
                jb        SITE1_STEP;
                cmp       R9, ESCAPE_SEQ_4;
                ja        SITE1_STEP;
                mov       R11, R8;
                add       R11, 3; // エスケープ列は3バイト
                cmp       RCX, R11;
                jb        SITE1_INSIDE; // 終端がエスケープ列の途中にある
                mov       R8, R11;
                jmp       SITE1_LOOP;
            SITE1_INSIDE:
                mov       RCX, R8; // 終端をエスケープ列の開始位置に戻す
                jmp       SITE1_DONE;
            SITE1_STEP:
                inc       R8;
                jmp       SITE1_LOOP;
            SITE1_DONE:
                lea       R11, [listFieldAdjustmentV137Site1ReturnAddress];
                jmp       qword ptr [R11];
            }
        }
    }

    // 同じ関数の中のもう1件の部分文字列コピー
    // （VA 0x2057935 の CString::GetSubstring 呼び出し）の直前に入る。
    // 役割は Site1 と同じで、一時 CString の置き場所が R14 になる点だけが違う。
    void listFieldAdjustmentV137Site2_hook()
    {
        version (X86_64)
        {
            asm
            {
                naked;
                mov       ECX, dword ptr [RAX]; // 元の命令（終端位置 = deque の先頭要素）
                lea       R14, [RSP + 0x80]; // 元の命令（一時 CString の置き場所）
                mov       RDI, R14; // 元の命令
                mov       RSI, R12; // 元の命令（対象のテキスト）
                mov       R10, qword ptr [R12]; // テキストのデータ
                xor       R8, R8; // 走査位置 = 0
            SITE2_LOOP:
                cmp       R8, RCX;
                jae       SITE2_DONE; // 終端が境界に一致する場合はそのまま使う
                movzx     R9, byte ptr [R10 + R8];
                cmp       R9, ESCAPE_SEQ_1;
                jb        SITE2_STEP;
                cmp       R9, ESCAPE_SEQ_4;
                ja        SITE2_STEP;
                mov       R11, R8;
                add       R11, 3; // エスケープ列は3バイト
                cmp       RCX, R11;
                jb        SITE2_INSIDE; // 終端がエスケープ列の途中にある
                mov       R8, R11;
                jmp       SITE2_LOOP;
            SITE2_INSIDE:
                mov       RCX, R8; // 終端をエスケープ列の開始位置に戻す
                jmp       SITE2_DONE;
            SITE2_STEP:
                inc       R8;
                jmp       SITE2_LOOP;
            SITE2_DONE:
                lea       R11, [listFieldAdjustmentV137Site2ReturnAddress];
                jmp       qword ptr [R11];
            }
        }
    }
}

DllError initListFieldAdjustmentV137(EU4Ver eu4Version)
{
    DllError e;
    if (eu4Version != EU4Ver.v1_37_5)
        return e;

    BytePattern.tempInstance()
        .findPattern("8B 08 48 8D 9C 24 80 00 00 00 48 89 DF 4C 89 E6");
    if (BytePattern.tempInstance().hasSize(1, "ListFieldAdjustment v1.37.5 site1"))
    {
        size_t address = BytePattern.tempInstance().getFirst().address;
        // 戻り先は GetSubstring 呼び出し直前の xor edx,edx
        listFieldAdjustmentV137Site1ReturnAddress = address + 16;
        PatchManager.instance().addJmpPatch(cast(void*) address,
            cast(void*) &listFieldAdjustmentV137Site1_hook, 16);
        writeln("JMP for listFieldAdjustmentV137Site1 created.");
    }
    else
    {
        e.unmatchdListFieldAdjustmentProc3Injector = true;
    }

    BytePattern.tempInstance()
        .findPattern("8B 08 4C 8D B4 24 80 00 00 00 4C 89 F7 4C 89 E6");
    if (BytePattern.tempInstance().hasSize(1, "ListFieldAdjustment v1.37.5 site2"))
    {
        size_t address = BytePattern.tempInstance().getFirst().address;
        // 戻り先は GetSubstring 呼び出し直前の xor edx,edx
        listFieldAdjustmentV137Site2ReturnAddress = address + 16;
        PatchManager.instance().addJmpPatch(cast(void*) address,
            cast(void*) &listFieldAdjustmentV137Site2_hook, 16);
        writeln("JMP for listFieldAdjustmentV137Site2 created.");
    }
    else
    {
        e.unmatchdListFieldAdjustmentProc3Injector = true;
    }

    return e;
}
