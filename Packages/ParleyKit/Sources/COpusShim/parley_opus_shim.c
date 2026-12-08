#include "parley_opus_shim.h"

int parley_opus_encoder_set_bitrate(OpusEncoder *st, opus_int32 bitrate) {
	return opus_encoder_ctl(st, OPUS_SET_BITRATE(bitrate));
}

int parley_opus_encoder_set_vbr(OpusEncoder *st, opus_int32 vbr) {
	return opus_encoder_ctl(st, OPUS_SET_VBR(vbr));
}

int parley_opus_encoder_set_complexity(OpusEncoder *st, opus_int32 complexity) {
	return opus_encoder_ctl(st, OPUS_SET_COMPLEXITY(complexity));
}

int parley_opus_encoder_reset(OpusEncoder *st) {
	return opus_encoder_ctl(st, OPUS_RESET_STATE);
}

int parley_opus_decoder_reset(OpusDecoder *st) {
	return opus_decoder_ctl(st, OPUS_RESET_STATE);
}
