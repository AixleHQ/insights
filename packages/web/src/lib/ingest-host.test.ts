import { afterEach, describe, expect, it } from "vitest";
import { config } from "@/lib/config";
import { resolveOtelCollectorUrl } from "./ingest-host";

describe("resolveOtelCollectorUrl", () => {
  const originalAppEnv = config.appEnv;

  afterEach(() => {
    config.appEnv = originalAppEnv;
  });

  it("resolves the staging collector over OTLP/HTTP", () => {
    config.appEnv = "staging";
    expect(resolveOtelCollectorUrl("http")).toBe("https://otel-staging.insights.example.com:4318");
  });

  it("resolves the staging collector over OTLP/gRPC", () => {
    config.appEnv = "staging";
    expect(resolveOtelCollectorUrl("grpc")).toBe("https://otel-staging.insights.example.com:4317");
  });

  it("resolves the production collector", () => {
    config.appEnv = "production";
    expect(resolveOtelCollectorUrl("http")).toBe("https://otel.insights.example.com:4318");
    expect(resolveOtelCollectorUrl("grpc")).toBe("https://otel.insights.example.com:4317");
  });

  it("falls back to the local collector for any other environment", () => {
    config.appEnv = "unknown";
    expect(resolveOtelCollectorUrl("http")).toBe("http://localhost:4318");
    expect(resolveOtelCollectorUrl("grpc")).toBe("http://localhost:4317");
  });

  it("defaults to the HTTP port when no protocol is given", () => {
    config.appEnv = "staging";
    expect(resolveOtelCollectorUrl()).toBe("https://otel-staging.insights.example.com:4318");
  });
});
