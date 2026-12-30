(function () {
  'use strict';
  let mediabunnyPromise;
  async function loadMediabunny() {
    if (!mediabunnyPromise) {
      mediabunnyPromise = import('https://cdn.jsdelivr.net/npm/mediabunny@1.66.8/+esm')
        .catch((error) => {
          mediabunnyPromise = null;
          throw error;
        });
    }
    return mediabunnyPromise;
  }

  async function compress(bytes, maxBytes, fileName) {
    const {
      Input, Output, Conversion, ALL_FORMATS, BlobSource,
      Mp4OutputFormat, BufferTarget, Quality
    } = await loadMediabunny();
    const extension = String(fileName || '').toLowerCase().split('.').pop();
    const sourceMime = extension === 'mov' ? 'video/quicktime'
      : extension === 'webm' ? 'video/webm'
      : extension === 'mkv' ? 'video/x-matroska'
      : 'video/mp4';
    const sourceBlob = new Blob([bytes], { type: sourceMime });
    const heights = [720, 540, 480, 360];
    const audioRates = [96000, 64000, 48000, 48000];

    for (let attempt = 0; attempt < heights.length; attempt++) {
      const input = new Input({
        source: new BlobSource(sourceBlob),
        formats: ALL_FORMATS
      });
      const duration = await input.computeDuration();
      const videoTrack = await input.getPrimaryVideoTrack();
      if (!videoTrack || !Number.isFinite(duration) || duration <= 0) {
        throw new Error('No usable video track.');
      }
      const audioTrack = await input.getPrimaryAudioTrack();
      const originalHeight = await videoTrack.getDisplayHeight();
      const height = Math.min(originalHeight, heights[attempt]);
      const audioBitrate = audioTrack ? audioRates[attempt] : 0;
      const totalBitrate = (maxBytes * 8 / duration) * 0.78;
      const videoBitrate = Math.max(32000, Math.floor(totalBitrate - audioBitrate));

      const output = new Output({
        format: new Mp4OutputFormat(),
        target: new BufferTarget()
      });
      const options = {
        input,
        output,
        tracks: 'primary',
        video: {
          codec: 'avc',
          height,
          frameRate: 24,
          quality: new Quality({ bitrate: videoBitrate }),
          forceTranscode: true
        },
        audio: audioTrack
          ? { codec: 'aac', bitrate: audioBitrate, forceTranscode: true }
          : { discard: true }
      };
      const conversion = await Conversion.init(options);
      if (!conversion.isValid) {
        throw new Error('The browser cannot encode this video with its audio track.');
      }
      await conversion.execute();
      const buffer = output.target.buffer;
      if (buffer && buffer.byteLength > 0 && buffer.byteLength < maxBytes) {
        return new Uint8Array(buffer);
      }
    }
    throw new Error('Compressed video remains above the upload limit.');
  }

  window.mickeyVideoCompression = Object.freeze({ compress });
})();
