# The image decoders' error codes as functions, for the decoder sources
# that compile under --safe (graphics/image/png_scan.w and its checked
# reader): checked code has no named constants, and graphics/image/image.w,
# which defines the same values as IMAGE_* constants, has raw pointers
# in its API (docs/projects/safe_mode_adoption.md).


int image_bad_format_error():
	return 701


int image_truncated_error():
	return 702


int image_limit_error():
	return 703


int image_unsupported_error():
	return 704


int image_checksum_error():
	return 705


int image_compressed_data_error():
	return 706
