package com.ryanheise.audioservice;

import android.support.v4.media.session.PlaybackStateCompat;
import io.flutter.embedding.engine.FlutterEngine;

public interface MusifyMediaHost {
    void attachMediaEngine(FlutterEngine engine);
    void decorateMediaState(PlaybackStateCompat.Builder state);
}
