#ifndef PARLEY_OPUS_SHIM_H
#define PARLEY_OPUS_SHIM_H

#include <opus.h>

/* opus_encoder_ctl / opus_decoder_ctl are variadic and cannot be called from Swift.
 * These wrappers expose the few requests Parley uses. */

int parley_opus_encoder_set_bitrate(OpusEncoder *st, opus_int32 bitrate);
int parley_opus_encoder_set_vbr(OpusEncoder *st, opus_int32 vbr);
int parley_opus_encoder_set_complexity(OpusEncoder *st, opus_int32 complexity);
int parley_opus_encoder_reset(OpusEncoder *st);
int parley_opus_decoder_reset(OpusDecoder *st);

#endif
