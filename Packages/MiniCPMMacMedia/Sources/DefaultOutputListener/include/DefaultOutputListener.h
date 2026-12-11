#pragma once

#include <CoreAudio/CoreAudio.h>

typedef struct MiniCPMDefaultOutputListener MiniCPMDefaultOutputListener;
typedef struct MiniCPMAudioObjectListener MiniCPMAudioObjectListener;

OSStatus MiniCPMAddDefaultOutputListener(
    void (^_Nonnull notify)(void), MiniCPMDefaultOutputListener *_Nullable *_Nonnull listener);

void MiniCPMRemoveDefaultOutputListener(MiniCPMDefaultOutputListener *_Nonnull listener);

OSStatus MiniCPMAddAudioObjectListener(
    AudioObjectID objectID,
    AudioObjectPropertySelector selector,
    AudioObjectPropertyScope scope,
    AudioObjectPropertyElement element,
    void (^_Nonnull notify)(void),
    MiniCPMAudioObjectListener *_Nullable *_Nonnull listener);

void MiniCPMRemoveAudioObjectListener(MiniCPMAudioObjectListener *_Nonnull listener);
