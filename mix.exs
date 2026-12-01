defmodule BAM.MixProject do
  use Mix.Project

  @version "0.1.0"

  def project do
    [
      app: :bam,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: aliases(),
      description: description(),
      package: package(),
      docs: docs(),
      name: "BAM",
      source_url: "https://github.com/baoulo/bam-elixir",
      test_coverage: [summary: [threshold: 90]],
      dialyzer: [plt_add_apps: [:mix, :ex_unit]]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  def cli do
    [
      preferred_envs: [bench: :test, "bam.bench": :test, ci: :test]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:ex_doc, "~> 0.38", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:stream_data, "~> 1.2", only: [:dev, :test]},
      {:benchee, "~> 1.4", only: [:dev, :test]},
      {:mox, "~> 1.2", only: :test}
    ]
  end

  defp aliases do
    [
      bench: ["bam.bench"],
      ci: [
        "format --check-formatted",
        "compile --warnings-as-errors",
        "credo --strict",
        "test --cover",
        "bam.tutorials"
      ]
    ]
  end

  defp description do
    "Streaming reader and writer for SAM and BAM alignment files, including BGZF, BAI, and CSI."
  end

  defp package do
    [
      licenses: ["MIT"],
      maintainers: ["Thanos Vassilakis"],
      links: %{"GitHub" => "https://github.com/baoulo/bam-elixir"},
      files: ~w(lib mix.exs README.md CHANGELOG.md LICENSE)
    ]
  end

  defp docs do
    [
      main: "readme",
      extras: [
        "README.md",
        "docs/sam-and-bam.md",
        "docs/compatibility.md",
        "docs/specification-notes.md",
        "docs/spec-coverage.md",
        "docs/benchmarks.md",
        "tutorials/reading-a-bam.livemd",
        "CHANGELOG.md"
      ],
      source_ref: "v#{@version}"
    ]
  end
end
