package config

import (
	"fmt"
	"log/slog"
	"os"
	"strconv"
)

type Config struct {
	Port        string
	LogLevel    slog.Level
	Environment string
	Version     string
}

// Load reads every setting from the environment. No config files, no defaults
// baked into the image beyond safe local values.
func Load() (Config, error) {
	c := Config{
		Port:        env("PORT", "8080"),
		Environment: env("ENVIRONMENT", "local"),
		Version:     env("APP_VERSION", "0.0.0-dev"),
	}

	if n, err := strconv.Atoi(c.Port); err != nil || n < 1 || n > 65535 {
		return c, fmt.Errorf("PORT must be 1-65535, got %q", c.Port)
	}

	level := slog.LevelInfo
	if raw := env("LOG_LEVEL", "info"); raw != "" {
		if err := level.UnmarshalText([]byte(raw)); err != nil {
			return c, fmt.Errorf("LOG_LEVEL must be one of debug|info|warn|error, got %q", raw)
		}
	}
	c.LogLevel = level
	return c, nil
}

func env(key, fallback string) string {
	if v, ok := os.LookupEnv(key); ok && v != "" {
		return v
	}
	return fallback
}