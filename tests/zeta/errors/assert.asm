; expect: rt:3: assertion failed: ROM overflow
    org 0x4000
    ASSERT $ > 0x8000, "ROM overflow"
