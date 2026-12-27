package dev.fujikit.usb;

import java.io.Closeable;
import java.io.IOException;

/**
 * Single-owner byte channel for an already claimed interface with no open PTP session.
 * Each operation returns the byte count, or throws. Never retry or replay a command.
 * RecipeReader takes ownership and closes the channel, including on failed reads.
 * The Android implementation is private. Implement this interface for test doubles.
 */
public interface BulkTransport extends Closeable {
    int send(byte[] command, int timeoutMillis) throws IOException;
    int receive(byte[] destination, int timeoutMillis) throws IOException;
}
