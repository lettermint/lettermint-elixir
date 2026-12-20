defmodule Lettermint.DependencyTest do
  use ExUnit.Case, async: true

  test "package dependency requirements exclude vulnerable Mint versions" do
    {:mint, requirement} = List.keyfind(Mix.Project.config()[:deps], :mint, 0)

    for version <- ["1.9.3", "1.10.0", "1.10.1", "1.10.2", "1.11.0"] do
      refute Version.match?(version, requirement)
    end

    assert Version.match?("1.12.0", requirement)
  end

  test "package dependency requirements exclude vulnerable HPAX versions" do
    {:hpax, requirement} = List.keyfind(Mix.Project.config()[:deps], :hpax, 0)

    refute Version.match?("1.1.0", requirement)
    assert Version.match?("1.1.1", requirement)
  end
end
