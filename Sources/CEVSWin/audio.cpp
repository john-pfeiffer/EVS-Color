// Sound output through Windows' audio session interface (WASAPI), and the fine timer a
// player needs.
#include "evswin.h"

#ifdef _WIN32

#ifndef NOMINMAX
#define NOMINMAX
#endif
#include <windows.h>
#include <audioclient.h>
#include <ksmedia.h>
#include <mmdeviceapi.h>
#include <mmreg.h>
#include <mmsystem.h>
#include <stdio.h>
#include <string.h>

#include "com.h"

// Named here and not through uuid.lib, whose contents differ between the Windows SDKs.
static const CLSID kEnumeratorClass = { 0xBCDE0395, 0xE52F, 0x467C, { 0x8E, 0x3D, 0xC4, 0x57, 0x92, 0x91, 0x69, 0x2E } };
static const IID kEnumeratorInterface = { 0xA95664D2, 0x9614, 0x4F35, { 0xA7, 0x46, 0xDE, 0x8D, 0xB6, 0x36, 0x17, 0xE6 } };
static const IID kClientInterface = { 0x1CB9AD4C, 0xDBFA, 0x4C32, { 0xB1, 0x78, 0xC2, 0xF5, 0x68, 0xA7, 0x03, 0xB2 } };
static const IID kRenderInterface = { 0xF294ACFC, 0x3146, 0x4483, { 0xA7, 0xBF, 0xAD, 0xDC, 0xA7, 0xC2, 0x60, 0xE2 } };
static const IID kClockInterface = { 0xCD63314F, 0x3FBA, 0x4A1B, { 0x81, 0x2C, 0xEF, 0x96, 0x35, 0x87, 0x28, 0xE7 } };
static const GUID kFloatSamples = { 0x00000003, 0x0000, 0x0010, { 0x80, 0x00, 0x00, 0xAA, 0x00, 0x38, 0x9B, 0x71 } };

struct EVSAudioOut {
    Com<IMMDevice> device;
    Com<IAudioClient> client;
    Com<IAudioRenderClient> render;
    Com<IAudioClock> clock;
    UINT32 bufferFrames = 0;
    UINT64 clockFrequency = 0;
    int channels = 0;
    bool ownsCom = false;
    bool started = false;
};

static void sayAudio(char *message, int size, const char *what, HRESULT result) {
    if (message && size > 0) {
        snprintf(message, (size_t)size, "%s (0x%08lx)", what, (unsigned long)result);
    }
}

EVSAudioOut *evs_audio_open(int rate, int channels, char *message, int messageSize) {
    if (message && messageSize > 0) {
        message[0] = 0;
    }
    if (rate < 8000 || channels < 1 || channels > 2) {
        sayAudio(message, messageSize, "sound of this form is not played", E_INVALIDARG);
        return nullptr;
    }
    EVSAudioOut *audio = new EVSAudioOut();
    HRESULT result = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    // A thread that already has COM in another form can use it as it is.
    audio->ownsCom = SUCCEEDED(result);
    const char *step = "no list of sound devices";
    Com<IMMDeviceEnumerator> enumerator;
    result = CoCreateInstance(kEnumeratorClass, nullptr, CLSCTX_ALL, kEnumeratorInterface, (void **)enumerator.put());
    if (SUCCEEDED(result)) {
        step = "no sound output";
        result = enumerator->GetDefaultAudioEndpoint(eRender, eConsole, audio->device.put());
    }
    if (SUCCEEDED(result)) {
        step = "the sound output could not be opened";
        result = audio->device->Activate(kClientInterface, CLSCTX_ALL, nullptr, (void **)audio->client.put());
    }
    if (SUCCEEDED(result)) {
        WAVEFORMATEXTENSIBLE format = {};
        format.Format.wFormatTag = WAVE_FORMAT_EXTENSIBLE;
        format.Format.nChannels = (WORD)channels;
        format.Format.nSamplesPerSec = (DWORD)rate;
        format.Format.wBitsPerSample = 32;
        format.Format.nBlockAlign = (WORD)(channels * 4);
        format.Format.nAvgBytesPerSec = (DWORD)(rate * channels * 4);
        format.Format.cbSize = sizeof(WAVEFORMATEXTENSIBLE) - sizeof(WAVEFORMATEX);
        format.Samples.wValidBitsPerSample = 32;
        format.dwChannelMask = channels == 1 ? SPEAKER_FRONT_CENTER : (SPEAKER_FRONT_LEFT | SPEAKER_FRONT_RIGHT);
        format.SubFormat = kFloatSamples;
        // A fifth of a second of room: enough to ride out a busy moment, little enough
        // that a pause is heard at once. Windows converts to what the device takes.
        const REFERENCE_TIME room = 2000000;
        const DWORD flags = 0x80000000 /* AUDCLNT_STREAMFLAGS_AUTOCONVERTPCM */ | 0x08000000 /* AUDCLNT_STREAMFLAGS_SRC_DEFAULT_QUALITY */;
        step = "the sound output does not take this sound";
        result = audio->client->Initialize(AUDCLNT_SHAREMODE_SHARED, flags, room, 0, &format.Format, nullptr);
    }
    if (SUCCEEDED(result)) {
        step = "the sound output could not be set up";
        result = audio->client->GetBufferSize(&audio->bufferFrames);
    }
    if (SUCCEEDED(result)) {
        result = audio->client->GetService(kRenderInterface, (void **)audio->render.put());
    }
    if (SUCCEEDED(result)) {
        result = audio->client->GetService(kClockInterface, (void **)audio->clock.put());
    }
    if (SUCCEEDED(result)) {
        result = audio->clock->GetFrequency(&audio->clockFrequency);
    }
    if (FAILED(result) || audio->clockFrequency == 0) {
        sayAudio(message, messageSize, step, result);
        // Closing may be the end of COM on this thread: nothing of it may be held then.
        enumerator.reset(nullptr);
        evs_audio_close(audio);
        return nullptr;
    }
    audio->channels = channels;
    return audio;
}

void evs_audio_close(EVSAudioOut *audio) {
    if (!audio) {
        return;
    }
    if (audio->client.get() && audio->started) {
        audio->client->Stop();
    }
    audio->clock.reset(nullptr);
    audio->render.reset(nullptr);
    audio->client.reset(nullptr);
    audio->device.reset(nullptr);
    bool ownsCom = audio->ownsCom;
    delete audio;
    if (ownsCom) {
        CoUninitialize();
    }
}

int evs_audio_room(EVSAudioOut *audio) {
    if (!audio) {
        return 0;
    }
    UINT32 waiting = 0;
    if (FAILED(audio->client->GetCurrentPadding(&waiting)) || waiting > audio->bufferFrames) {
        return 0;
    }
    return (int)(audio->bufferFrames - waiting);
}

int evs_audio_write(EVSAudioOut *audio, const float *samples, int frames) {
    if (!audio || !samples || frames < 1) {
        return 0;
    }
    int room = evs_audio_room(audio);
    int count = frames < room ? frames : room;
    if (count < 1) {
        return 0;
    }
    BYTE *to = nullptr;
    if (FAILED(audio->render->GetBuffer((UINT32)count, &to)) || !to) {
        return 0;
    }
    memcpy(to, samples, (size_t)count * (size_t)audio->channels * sizeof(float));
    return SUCCEEDED(audio->render->ReleaseBuffer((UINT32)count, 0)) ? count : 0;
}

int evs_audio_start(EVSAudioOut *audio) {
    if (!audio) {
        return 0;
    }
    if (!audio->started) {
        audio->started = SUCCEEDED(audio->client->Start());
    }
    return audio->started ? 1 : 0;
}

void evs_audio_stop(EVSAudioOut *audio) {
    if (!audio) {
        return;
    }
    audio->client->Stop();
    // Also sets the count of what was played back to nought.
    audio->client->Reset();
    audio->started = false;
}

double evs_audio_played(EVSAudioOut *audio) {
    if (!audio) {
        return -1;
    }
    UINT64 position = 0;
    if (FAILED(audio->clock->GetPosition(&position, nullptr))) {
        return -1;
    }
    return (double)position / (double)audio->clockFrequency;
}

void evs_timer_fine(int on) {
    if (on) {
        timeBeginPeriod(1);
    } else {
        timeEndPeriod(1);
    }
}

double evs_clock_seconds(void) {
    static LARGE_INTEGER frequency = {};
    if (frequency.QuadPart == 0) {
        QueryPerformanceFrequency(&frequency);
    }
    LARGE_INTEGER now = {};
    QueryPerformanceCounter(&now);
    return (double)now.QuadPart / (double)frequency.QuadPart;
}

#else

#include <stdio.h>
#include <time.h>

// Not on Windows: no sound, which is enough to build what lies above this.
EVSAudioOut *evs_audio_open(int, int, char *message, int messageSize) {
    if (message && messageSize > 0) {
        snprintf(message, (size_t)messageSize, "%s", "not on Windows");
    }
    return nullptr;
}
void evs_audio_close(EVSAudioOut *) {}
int evs_audio_room(EVSAudioOut *) { return 0; }
int evs_audio_write(EVSAudioOut *, const float *, int) { return 0; }
int evs_audio_start(EVSAudioOut *) { return 0; }
void evs_audio_stop(EVSAudioOut *) {}
double evs_audio_played(EVSAudioOut *) { return -1; }
void evs_timer_fine(int) {}
double evs_clock_seconds(void) {
    struct timespec now = {};
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (double)now.tv_sec + (double)now.tv_nsec / 1e9;
}

#endif
