#pragma once

#include <CoreAudio/CoreAudio.h>

typedef struct MiniCPMDefaultOutputListener MiniCPMDefaultOutputListener;

OSStatus MiniCPMAddDefaultOutputListener(
    void (^_Nonnull notify)(void), MiniCPMDefaultOutputListener *_Nullable *_Nonnull listener);

void MiniCPMRemoveDefaultOutputListener(MiniCPMDefaultOutputListener *_Nonnull listener);
