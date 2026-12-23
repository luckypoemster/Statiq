#!/usr/bin/env bash
set -euo pipefail

# Publish Markdown posts from blog/input/posts/ (Title and Published in the
# YAML header, then a line with --- followed by the body). Pages go under
# blog/input/pages/. Optional site overrides go in blog/settings.yml.
# Local Linux x64 build: bash build-vercel.sh. Static files: output/.
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT

sdk_version=10.0.405
sdk_hash=04194d97c08e371b9a91fa0617ad23dc6b228d3f7c776201c01af1433d569f95f3f30c88c6617c3bbc70f54eb8b4c4333a8b02bdb3ec80fb684dce54e2a37da5
if command -v dotnet >/dev/null 2>&1 && [[ $(dotnet --version) == "$sdk_version" ]]; then
  dotnet_bin=$(command -v dotnet)
else
  curl --fail --silent --show-error --location --retry 2 \
    "https://builds.dotnet.microsoft.com/dotnet/Sdk/$sdk_version/dotnet-sdk-$sdk_version-linux-x64.tar.gz" \
    --output "$stage/dotnet.tar.gz"
  printf '%s  %s\n' "$sdk_hash" "$stage/dotnet.tar.gz" | sha512sum --check
  mkdir "$stage/dotnet"
  tar -xzf "$stage/dotnet.tar.gz" -C "$stage/dotnet"
  dotnet_bin="$stage/dotnet/dotnet"
  export DOTNET_ROOT="$stage/dotnet"
fi
export DOTNET_CLI_TELEMETRY_OPTOUT=1 DOTNET_NOLOGO=1

# Keep the fork's framework source and sample site untouched. Build them
# in a fresh directory with patched packages; leave NuGet audit enabled.
cp -a "$root"/src "$root"/Directory.Build.props "$root"/nuget.config "$root"/LICENSE.md "$root"/icon.png "$root"/stylecop.json "$root"/.editorconfig "$stage/"
sed -i 's/Include="Microsoft.SourceLink.GitHub" Version="8.0.0"/Include="Microsoft.SourceLink.GitHub" Version="10.0.405"/' "$stage/Directory.Build.props"
sed -i 's/Include="AngleSharp" Version="1.4.0"/Include="AngleSharp" Version="1.11.3"/' "$stage/src/core/Statiq.Common/Statiq.Common.csproj"
sed -i 's/Include="YamlDotNet" Version="16.3.0"/Include="YamlDotNet" Version="18.1.2"/' "$stage/src/extensions/Statiq.Yaml/Statiq.Yaml.csproj"
cat > "$stage/Directory.Build.targets" <<'STQ_XML'
<Project>
  <ItemGroup>
    <PackageReference Include="System.Security.Cryptography.Pkcs" Version="10.0.16" />
    <PackageReference Include="System.Security.Cryptography.Xml" Version="10.0.16" Condition="'$(MSBuildProjectName)' != 'Statiq.Razor' And '$(MSBuildProjectName)' != 'Statiq.Web.Hosting'" />
    <PackageReference Include="YamlDotNet" Version="18.1.2" Condition="'$(MSBuildProjectName)' != 'Statiq.Yaml'" />
  </ItemGroup>
</Project>
STQ_XML

app="$stage/blog"
mkdir -p "$app/input" "$app/theme"
cp "$root/examples/Statiq.Web.Examples/Program.cs" "$app/Program.cs"
sed 's@\.\.\\\.\.\\src@..\\src@' "$root/examples/Statiq.Web.Examples/Statiq.Web.Examples.csproj" > "$app/Blog.csproj"

theme_commit=ad639891c4469a2c9fc1d16b0ef8f99e975e82d8
git -C "$app/theme" init --quiet
git -C "$app/theme" fetch --quiet --depth=1 https://github.com/luckypoemster/scb "$theme_commit"
git -C "$app/theme" checkout --quiet --detach FETCH_HEAD
[[ $(git -C "$app/theme" rev-parse HEAD) == "$theme_commit" ]]
sed -i 's/^ArchivePageSize: 3$/ArchivePageSize: 5/' "$app/theme/input/index.cshtml"

cat > "$app/settings.yml" <<'STQ_YAML'
SiteTitle: Statiq Blog
LinksUseHttps: true
GenerateSearchIndex: true
MirrorResources: false
DateTimeDisplayCulture: en-US
STQ_YAML
if [[ ${VERCEL_PROJECT_PRODUCTION_URL:-} =~ ^[A-Za-z0-9.-]+$ ]]; then
  printf 'Host: %s\n' "$VERCEL_PROJECT_PRODUCTION_URL" >> "$app/settings.yml"
fi
if [[ -d "$root/blog/input" ]]; then
  cp -a "$root/blog/input/." "$app/input/"
fi
if [[ -f "$root/blog/settings.yml" ]]; then
  cp "$root/blog/settings.yml" "$app/settings.yml"
fi
# The theme's archive produces no landing page before the first post.
if [[ ! -e "$app/input/index.cshtml" && ! -e "$app/input/index.md" ]] &&
   [[ ! -d "$app/input/posts" || -z $(find "$app/input/posts" -type f -name '*.md' -print -quit) ]]; then
  cat > "$app/input/index.cshtml" <<'STQ_INDEX'
Title: Home
---
<p class="text-center">No posts yet.</p>
STQ_INDEX
fi

"$dotnet_bin" build "$app/Blog.csproj" --configuration Release --nologo \
  -p:EnableSourceLink=false -p:EnableSourceControlManagerQueries=false \
  -p:UseSharedCompilation=false -maxcpucount:2
(cd "$app" && "$dotnet_bin" bin/Release/net10.0/Blog.dll)
test -s "$app/output/index.html"
test -s "$app/output/scss/clean-blog.css"
rm -rf -- "$root/output"
mv "$app/output" "$root/output"
