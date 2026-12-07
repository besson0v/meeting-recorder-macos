# Компоненты установочного образа

- Движок [whisper.cpp](https://github.com/ggml-org/whisper.cpp/tree/197887742188b0ca0368e350b6815e57a80e1375) и его библиотеки под лицензией MIT. В комплекте `whisper-cli` и `whisper-vad-speech-segments`.
- [Whisper Large v3 Turbo Q5_0](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3-turbo-q5_0.bin) под лицензией MIT. Полная [Whisper Large v3](https://huggingface.co/ggerganov/whisper.cpp/blob/main/ggml-large-v3.bin) загружается по запросу.
- Модель [Silero VAD v6.2.0](https://huggingface.co/ggml-org/whisper-vad/blob/main/ggml-silero-v6.2.0.bin) под [лицензией MIT](https://github.com/snakers4/silero-vad/blob/master/LICENSE).
- [LocalVQE](https://github.com/localai-org/LocalVQE/tree/7f61cd05095d42e56a135b303f5bb4d761da22b9) с моделью v1.4 AEC 200K под Apache-2.0 и [ggml](https://github.com/ggml-org/ggml/tree/c044a8eeae2591faa0950c8b5e514cbc4bbfc4ca) под MIT. При сборке применён [патч ggml из LocalVQE](https://github.com/localai-org/LocalVQE/tree/7f61cd05095d42e56a135b303f5bb4d761da22b9/ggml/patches/ggml-gru.patch).

Копии лицензий находятся в `Contents/Resources/Whisper` и `Contents/Resources/LocalVQE` внутри приложения.

Все исполняемые файлы и библиотеки собраны для arm64 с `CMAKE_OSX_DEPLOYMENT_TARGET=15.0`. Библиотеки Whisper ищутся в той же папке, где находятся его исполняемые файлы. LocalVQE собран с обработкой на CPU.
