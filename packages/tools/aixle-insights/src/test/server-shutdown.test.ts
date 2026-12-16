import { describe, expect, it, vi } from "vitest";
import { EventEmitter } from "node:events";
import { wireParentExitShutdown } from "../server.js";

describe("wireParentExitShutdown", () => {
  it("calls shutdown when the stream emits 'end'", () => {
    const stdin = new EventEmitter();
    const shutdown = vi.fn();

    wireParentExitShutdown(stdin, shutdown);
    stdin.emit("end");

    expect(shutdown).toHaveBeenCalledTimes(1);
  });

  it("calls shutdown when the stream emits 'close'", () => {
    const stdin = new EventEmitter();
    const shutdown = vi.fn();

    wireParentExitShutdown(stdin, shutdown);
    stdin.emit("close");

    expect(shutdown).toHaveBeenCalledTimes(1);
  });

  it("calls shutdown once per event, not once per listener registration", () => {
    const stdin = new EventEmitter();
    const shutdown = vi.fn();

    wireParentExitShutdown(stdin, shutdown);
    stdin.emit("end");
    stdin.emit("close");

    expect(shutdown).toHaveBeenCalledTimes(2);
  });

  it("does not call shutdown for unrelated events", () => {
    const stdin = new EventEmitter();
    const shutdown = vi.fn();

    wireParentExitShutdown(stdin, shutdown);
    stdin.emit("data", Buffer.from("irrelevant"));
    // Add a listener to consume the error event so EventEmitter doesn't throw
    stdin.once("error", () => {});
    stdin.emit("error", new Error("irrelevant"));

    expect(shutdown).not.toHaveBeenCalled();
  });
});
