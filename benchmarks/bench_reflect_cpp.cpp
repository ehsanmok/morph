#include <algorithm>
#include <chrono>
#include <cstdint>
#include <iomanip>
#include <iostream>
#include <optional>
#include <string>
#include <vector>

#include <rfl.hpp>
#include <rfl/cbor.hpp>
#include <rfl/json.hpp>
#include <rfl/msgpack.hpp>
#include <rfl/toml.hpp>
#include <rfl/yaml.hpp>

struct Address {
  std::string street;
  std::string city;
  std::string state;
  std::string zip_code;
};

struct User {
  int64_t id;
  std::string first_name;
  std::string last_name;
  std::string email;
  bool active;
  double score;
  std::vector<std::string> tags;
  Address address;
  std::optional<std::string> bio;
};

struct UserSummary {
  int64_t id;
  std::string first_name;
  std::string email;
};

static User make_user() {
  return User{
      .id = 42001,
      .first_name = "Alice",
      .last_name = "Wonderland",
      .email = "alice@modular.com",
      .active = true,
      .score = 98.75,
      .tags = {"mojo", "simd", "reflection"},
      .address =
          Address{
              .street = "123 Performance Way",
              .city = "San Francisco",
              .state = "CA",
              .zip_code = "94105",
          },
      .bio = "Systems engineer building high-throughput Mojo pipelines.",
  };
}

template <typename Fn>
static double bench_median5(int iters, Fn&& fn) {
  std::vector<double> trials;
  trials.reserve(5);
  // warmup
  for (int i = 0; i < std::min(iters, 1000); ++i) fn();
  for (int t = 0; t < 5; ++t) {
    auto t0 = std::chrono::steady_clock::now();
    for (int i = 0; i < iters; ++i) fn();
    auto t1 = std::chrono::steady_clock::now();
    double ns =
        std::chrono::duration<double, std::nano>(t1 - t0).count() / iters;
    trials.push_back(ns);
  }
  std::sort(trials.begin(), trials.end());
  return trials[2];
}

static void report(const std::string& name, double ns_op, size_t bytes) {
  double mb_s = (bytes > 0 && ns_op > 0) ? (double(bytes) / ns_op) * 1000.0 : 0.0;
  std::cout << std::left << std::setw(28) << name
            << std::right << std::setw(7) << int64_t(ns_op + 0.5) << " ns/op";
  if (bytes > 0) {
    std::cout << "  (" << std::setw(5) << int64_t(mb_s + 0.5) << " MB/s)";
  }
  std::cout << "\n";
}

int main() {
  const User u = make_user();
  const auto j_compact = rfl::json::write(u);
  const auto j_pretty = rfl::json::write(u, YYJSON_WRITE_PRETTY);
  const auto j_camel = rfl::json::write<rfl::SnakeCaseToCamelCase>(u);
  const auto t_str = rfl::toml::write(u);
  const auto y_str = rfl::yaml::write(u);
  const auto mp_map = rfl::msgpack::write(u);
  const auto mp_arr = rfl::msgpack::write<rfl::NoFieldNames>(u);
  const auto cb_map = rfl::cbor::write(u);
  const auto cb_arr = rfl::cbor::write<rfl::NoFieldNames>(u);

  std::cout << "=== reflect-cpp (C++20, clang++ 18 -O3 -march=native) ===\n";
  std::cout << "Payload sizes: JSON=" << j_compact.size()
            << "B, TOML=" << t_str.size()
            << "B, YAML=" << y_str.size()
            << "B, MsgPack(map/arr)=" << mp_map.size() << "/" << mp_arr.size()
            << "B, CBOR(map/arr)=" << cb_map.size() << "/" << cb_arr.size()
            << "B\n\n";

  volatile int64_t sink = 0;
  const int iters = 20000;

  report("json_write_compact", bench_median5(iters, [&] {
    auto s = rfl::json::write(u);
    sink += s.size();
  }), j_compact.size());

  report("json_write_pretty", bench_median5(iters, [&] {
    auto s = rfl::json::write(u, YYJSON_WRITE_PRETTY);
    sink += s.size();
  }), j_pretty.size());

  report("json_write_camelCase", bench_median5(iters, [&] {
    auto s = rfl::json::write<rfl::SnakeCaseToCamelCase>(u);
    sink += s.size();
  }), j_camel.size());

  report("json_read", bench_median5(iters, [&] {
    auto r = rfl::json::read<User>(j_compact).value();
    sink += r.id;
  }), j_compact.size());

  report("toml_write", bench_median5(iters, [&] {
    auto s = rfl::toml::write(u);
    sink += s.size();
  }), t_str.size());

  report("toml_read", bench_median5(iters, [&] {
    auto r = rfl::toml::read<User>(t_str).value();
    sink += r.id;
  }), t_str.size());

  report("yaml_write", bench_median5(iters, [&] {
    auto s = rfl::yaml::write(u);
    sink += s.size();
  }), y_str.size());

  report("yaml_read", bench_median5(iters, [&] {
    auto r = rfl::yaml::read<User>(y_str).value();
    sink += r.id;
  }), y_str.size());

  report("msgpack_write (map)", bench_median5(iters, [&] {
    auto b = rfl::msgpack::write(u);
    sink += b.size();
  }), mp_map.size());

  report("msgpack_read (map)", bench_median5(iters, [&] {
    auto r = rfl::msgpack::read<User>(mp_map).value();
    sink += r.id;
  }), mp_map.size());

  report("msgpack_write (as_array)", bench_median5(iters, [&] {
    auto b = rfl::msgpack::write<rfl::NoFieldNames>(u);
    sink += b.size();
  }), mp_arr.size());

  report("msgpack_read (as_array)", bench_median5(iters, [&] {
    auto r = rfl::msgpack::read<User, rfl::NoFieldNames>(mp_arr).value();
    sink += r.id;
  }), mp_arr.size());

  report("cbor_write (map)", bench_median5(iters, [&] {
    auto b = rfl::cbor::write(u);
    sink += b.size();
  }), cb_map.size());

  report("cbor_read (map)", bench_median5(iters, [&] {
    auto r = rfl::cbor::read<User>(cb_map).value();
    sink += r.id;
  }), cb_map.size());

  report("cbor_write (as_array)", bench_median5(iters, [&] {
    auto b = rfl::cbor::write<rfl::NoFieldNames>(u);
    sink += b.size();
  }), cb_arr.size());

  report("cbor_read (as_array)", bench_median5(iters, [&] {
    auto r = rfl::cbor::read<User, rfl::NoFieldNames>(cb_arr).value();
    sink += r.id;
  }), cb_arr.size());

  const int xiters = 200000;
  report("transform_as_type", bench_median5(xiters, [&] {
    auto s = rfl::as<UserSummary>(u);
    sink += s.id;
  }), 0);

  report("transform_replace", bench_median5(xiters, [&] {
    auto u2 = rfl::replace(u, rfl::make_field<"first_name">(std::string("Bob")));
    sink += u2.id;
  }), 0);

  if (sink == -1) std::cout << "never\n";
  return 0;
}
