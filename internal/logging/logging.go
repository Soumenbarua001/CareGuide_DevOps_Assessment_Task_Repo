package logging

import (
	"log/slog"
	"os"
)

// New returns a JSON logger writing to stdout. Field names are kept stable and
// low-cardinality so Grafana Alloy can promote them to Loki labels.
func New(level slog.Level, environment, version string) *slog.Logger {
	handler := slog.NewJSONHandler(os.Stdout, &slog.HandlerOptions{
		Level: level,
		ReplaceAttr: func(groups []string, a slog.Attr) slog.Attr {
			if len(groups) == 0 && a.Key == slog.TimeKey {
				a.Key = "timestamp"
			}
			return a
		},
	})
	return slog.New(handler).With(
		"service", "devops-task",
		"environment", environment,
		"version", version,
	)
}