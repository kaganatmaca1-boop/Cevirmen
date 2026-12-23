# Test audio sources

All files: PCM s16le, mono, 16000 Hz. Reference text in same-stem `.txt` (UTF-8).

## en.wav / en.txt

- Corpus: LibriSpeech ASR corpus (Panayotov, Chen, Povey, Khudanpur, ICASSP 2015), utterance `1272-128104-0001`, dev-clean. Read speech from LibriVox public-domain audiobooks.
- Retrieved via the Hugging Face mirror `hf-internal-testing/librispeech_asr_dummy` (config `clean`, split `validation`, row 1): https://huggingface.co/datasets/hf-internal-testing/librispeech_asr_dummy
- Original: https://www.openslr.org/12
- License: CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). Redistribution permitted with attribution.
- Duration 4.82 s. Reference is the official LibriSpeech transcript (upper case, no punctuation).
- Changes: decoded and resampled to 16 kHz mono s16le with ffmpeg.

## tr1.wav, tr2.wav, zh.wav: Google FLEURS

- Corpus: FLEURS, Few-shot Learning Evaluation of Universal Representations of Speech (Conneau et al., 2022, arXiv:2205.12446). Human read speech of FLoRes-101 sentences.
- Dataset page: https://huggingface.co/datasets/google/fleurs
- License: CC BY 4.0 (https://creativecommons.org/licenses/by/4.0/). Redistribution permitted with attribution. Attribution: Google, FLEURS dataset.
- Retrieved 2026-12-23 directly from the repository files (dev split):
  - https://huggingface.co/datasets/google/fleurs/resolve/main/data/tr_tr/dev.tsv
  - https://huggingface.co/datasets/google/fleurs/resolve/main/data/tr_tr/audio/dev.tar.gz
  - https://huggingface.co/datasets/google/fleurs/resolve/main/data/cmn_hans_cn/dev.tsv
  - https://huggingface.co/datasets/google/fleurs/resolve/main/data/cmn_hans_cn/audio/dev.tar.gz
- Reference text: the `raw_transcription` column (column 3) of `dev.tsv`, unchanged. A Whisper-to-reference comparison should normalise case and punctuation.
- Changes: re-encoded with ffmpeg to PCM s16le, mono, 16 kHz. No trimming, gain or filtering.

| File | FLEURS id | Original file (dev) | Speaker | Duration | Peak |
| --- | --- | --- | --- | --- | --- |
| tr1.wav | 1577 | `17226531993072440140.wav` | male | 9.00 s | 0.0 dBFS (2 peak samples, minor clipping) |
| tr2.wav | 1622 | `14384826476459094569.wav` | male | 7.08 s | -4.6 dBFS |
| zh.wav | 1577 | `13719601250695601702.wav` | female | 3.66 s | -9.9 dBFS |

Selection note: the shortest Turkish dev clips (4–5 s) were rejected because they peak around -37 dBFS, which is too quiet for a fair benchmark. tr1 and zh are the same FLoRes sentence (id 1577), so they can also be used as a translation pair.
