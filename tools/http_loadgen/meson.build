project('http_loadgen', 'c',
  default_options: [
    'c_std=gnu11',
    'buildtype=release',
    'optimization=3',
    'b_lto=true',
    'b_ndebug=true',
    'warning_level=2',
  ]
)

cc = meson.get_compiler('c')
threads = dependency('threads')

c_args = [
  '-march=native',
  '-mtune=native',
  '-fno-plt',
  '-fomit-frame-pointer',
]

executable('http_loadgen', 'http_loadgen.c',
  c_args: c_args,
  dependencies: [threads],
)
