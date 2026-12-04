#pragma once
// The verified prefix ends after the six keyboard slots of report 1.
static const uint8_t layout[] = {
  0x05,1,0x09,6,0xa1,1,0x85,1,0x05,7,0x19,0xe0,0x29,0xe7,0x15,0,0x25,1,
  0x75,1,0x95,8,0x81,2,0x95,1,0x75,8,0x81,1,0x95,5,0x75,1,0x05,8,0x19,1,
  0x29,5,0x91,2,0x95,1,0x75,3,0x91,1,0x95,6,0x75,8,0x15,0,0x26,0xff,0,
  0x05,7,0x19,0,0x29,0xff,0x81,0,0x05,0x0c,0x75,1,0x95,1,0x09,0xb8,
  0x15,0,0x25,1,0x81,2,0x05,0xff,0x09,3,0x75,7,0x95,1,0x81,2,0xc0
};

typedef enum { Idle, Pressed, Solo, Chord, Invalid } Transition;
typedef struct { bool down, chord, recovering, other; } KeyState;

static Transition decode(KeyState *state, const uint8_t *report, CFIndex length) {
    if (length==10 && report[0]==1) { ++report; --length; }
    if (length!=9) { state->recovering=true; return Invalid; }
    bool caps=false, other=report[0]!=0 || report[8]!=0;
    for (int i=2;i<8;i++) {
        unsigned key=report[i];
        if (key>=1 && key<=3) { state->recovering=true; return Invalid; }
        if (key==0x39) caps=true;
        else if (key) other=true;
    }
    if (state->recovering) {
        if (!caps && !other) *state=(KeyState){0};
        return Idle;
    }
    Transition result=Idle;
    if (caps && !state->down) {
        state->chord=state->other || other;
        result=Pressed;
    } else if (caps && other) {
        state->chord=true;
    } else if (!caps && state->down) {
        result=(state->chord || other) ? Chord : Solo;
    }
    state->down=caps; state->other=other;
    return result;
}
