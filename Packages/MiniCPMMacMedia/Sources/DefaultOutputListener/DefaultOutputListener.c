#include "DefaultOutputListener.h"
#include <Block.h>
#include <dispatch/dispatch.h>
#include <stdlib.h>

struct MiniCPMDefaultOutputListener {
    AudioObjectPropertyListenerBlock block;
};

static const AudioObjectPropertyAddress defaultOutput = {
    kAudioHardwarePropertyDefaultOutputDevice,
    kAudioObjectPropertyScopeGlobal,
    kAudioObjectPropertyElementMain,
};

OSStatus MiniCPMAddDefaultOutputListener(
    void (^notify)(void), MiniCPMDefaultOutputListener **listener) {
    *listener = NULL;
    MiniCPMDefaultOutputListener *state = malloc(sizeof(*state));
    if (!state) return kAudioHardwareUnspecifiedError;

    // The HAL requires the exact same block when unregistering. Calling the two
    // APIs from Swift separately can bridge the closure to different blocks.
    state->block = Block_copy(^(UInt32 count, const AudioObjectPropertyAddress *addresses) {
        (void)count;
        (void)addresses;
        notify();
    });
    OSStatus result = AudioObjectAddPropertyListenerBlock(
        kAudioObjectSystemObject, &defaultOutput, dispatch_get_main_queue(), state->block);
    if (result != noErr) {
        Block_release(state->block);
        free(state);
        return result;
    }
    *listener = state;
    return noErr;
}

void MiniCPMRemoveDefaultOutputListener(MiniCPMDefaultOutputListener *listener) {
    AudioObjectRemovePropertyListenerBlock(
        kAudioObjectSystemObject, &defaultOutput, dispatch_get_main_queue(), listener->block);
    Block_release(listener->block);
    free(listener);
}
