# Bots that stream the same audio at different Opus qualities. See bots.py.
# Python 3.11: pymumble 1.6.1 still calls ssl.wrap_socket, which 3.12 removed.
FROM python:3.11-slim
RUN apt-get update \
 && apt-get install -y --no-install-recommends ffmpeg libopus0 \
 && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir pymumble==1.6.1 opuslib==3.0.1
COPY bots.py /bots.py
ENTRYPOINT ["python", "-u", "/bots.py"]
