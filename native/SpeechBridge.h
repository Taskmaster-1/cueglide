#include "moonshine-c-api.h"

// The library owns the C strings for the lifetime of this synchronous call.
static inline int32_t cue_load_speech(const char *directory, int studio) {
    const struct moonshine_option_t options[] = {
        {"transcription_interval", "0.064"},
        {"vad_window_duration", "0.192"},
        {"vad_look_behind_sample_count", "4096"},
        {"vad_threshold", "0.38"},
        {"identify_speakers", "false"},
        // Keep the vocabulary bias last. Dictation omits this option.
        {"keyterms", "bar chart,line chart,legend,below,above,top,bottom,left,right,undo,reset,stop"}
    };
    return moonshine_load_transcriber_from_files(
        directory, MOONSHINE_MODEL_ARCH_MEDIUM_STREAMING, options,
        sizeof(options) / sizeof(options[0]) - (studio ? 0 : 1), MOONSHINE_HEADER_VERSION);
}
