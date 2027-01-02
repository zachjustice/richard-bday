import { assertEquals } from "https://deno.land/std/assert/mod.ts"
import { wrapIndex } from "../../app/javascript/lib/playlist.js"

// Load the controller with a minimal Stimulus base so it can run without a
// browser or the importmap runtime.
const source = await Deno.readTextFile(new URL("../../app/javascript/controllers/music_player_controller.js", import.meta.url))
const controllerSource = source
  .replace('import { Controller } from "@hotwired/stimulus"', "class Controller {}")
  .replace('from "concerns/focus_trap"', `from "${new URL("../../app/javascript/concerns/focus_trap.js", import.meta.url)}"`)
  .replace('from "lib/playlist"', `from "${new URL("../../app/javascript/lib/playlist.js", import.meta.url)}"`)
const { default: MusicPlayerController } = await import(`data:text/javascript,${encodeURIComponent(controllerSource)}`)

const SONGS = [
  { id: 1, title: "One", artist: "A", file: "/one.mp3", credit_url: "#", duration: 60 },
  { id: 2, title: "Two", artist: "B", file: "/two.mp3", credit_url: "#", duration: 60 },
  { id: 3, title: "Three", artist: "C", file: "/three.mp3", credit_url: "#", duration: 60 },
]

function fakeClassList(initial = []) {
  const set = new Set(initial)
  return {
    add(c) { set.add(c) },
    remove(c) { set.delete(c) },
    toggle(c, force) { force ? set.add(c) : set.delete(c) },
    contains(c) { return set.has(c) },
  }
}

function fakeElement(classes = []) {
  const attrs = {}
  return {
    classList: fakeClassList(classes),
    style: {},
    textContent: "",
    href: "",
    innerHTML: "",
    value: "",
    attrs,
    setAttribute(name, value) { attrs[name] = value },
    addEventListener() {},
    removeEventListener() {},
    querySelectorAll() { return [] },
  }
}

function fakeAudio({ playResult = "resolve" } = {}) {
  const listeners = {}
  const audio = {
    src: "",
    paused: true,
    volume: 1,
    currentTime: 0,
    duration: NaN,
    playResult,
    listeners,
    addEventListener(name, fn) { (listeners[name] ||= []).push(fn) },
    removeEventListener(name, fn) { listeners[name] = (listeners[name] || []).filter(f => f !== fn) },
    emit(name) { for (const fn of [...(listeners[name] || [])]) fn() },
    play() {
      audio.paused = false
      if (audio.playResult === "reject") {
        return Promise.reject(new Error("NotAllowedError")).catch(error => {
          audio.paused = true
          audio.emit("pause")
          throw error
        })
      }
      audio.emit("play")
      return Promise.resolve()
    },
    pause() { audio.paused = true; audio.emit("pause") },
  }
  return audio
}

async function withController(fn, { songs = SONGS, audio = fakeAudio(), fetchOk = true } = {}) {
  const originals = { document: globalThis.document, fetch: globalThis.fetch, error: console.error }
  globalThis.document = { body: { style: {} }, activeElement: null, addEventListener() {}, removeEventListener() {} }
  globalThis.fetch = () => Promise.resolve({ ok: fetchOk, status: fetchOk ? 200 : 500, json: () => Promise.resolve(songs) })
  console.error = () => {}
  try {
    const controller = new MusicPlayerController()
    controller.modalTarget = fakeElement(["hidden"])
    controller.audioTarget = audio
    controller.playIconTarget = fakeElement()
    controller.pauseIconTarget = fakeElement(["hidden"])
    controller.playPauseButtonTarget = fakeElement()
    controller.hasPlayPauseButtonTarget = true
    for (const name of ["currentTime", "totalTime", "progress", "progressBar", "songTitle", "artistName", "artistLink", "searchInput", "songList"]) {
      controller[`${name}Target`] = fakeElement()
    }
    controller.connect()
    await flush()
    await fn(controller, audio)
  } finally {
    globalThis.document = originals.document
    globalThis.fetch = originals.fetch
    console.error = originals.error
  }
}

const flush = () => new Promise(resolve => setTimeout(resolve, 0))

function showsPlaying(controller) {
  return controller.playIconTarget.classList.contains("hidden") &&
    !controller.pauseIconTarget.classList.contains("hidden") &&
    controller.playPauseButtonTarget.attrs["aria-label"] === "Pause"
}

function showsPaused(controller) {
  return !controller.playIconTarget.classList.contains("hidden") &&
    controller.pauseIconTarget.classList.contains("hidden") &&
    controller.playPauseButtonTarget.attrs["aria-label"] === "Play"
}

Deno.test("wrapIndex wraps both directions and rejects empty playlists", () => {
  assertEquals(wrapIndex(-1, 3), 2)
  assertEquals(wrapIndex(3, 3), 0)
  assertEquals(wrapIndex(1, 3), 1)
  assertEquals(wrapIndex(-4, 3), 2)
  assertEquals(wrapIndex(0, 0), null)
  assertEquals(wrapIndex(-1, 0), null)
  assertEquals(wrapIndex(NaN, 3), 0)
})

Deno.test("previous from the first song selects the last song", async () => {
  await withController(async (controller, audio) => {
    controller.previousSong()
    await flush()
    assertEquals(controller.currentSongIndex, 2)
    assertEquals(audio.src, "/three.mp3")
    assertEquals(controller.songTitleTarget.textContent, "Three")
    controller.nextSong()
    await flush()
    assertEquals(controller.currentSongIndex, 0)
    assertEquals(audio.src, "/one.mp3")
  })
})

Deno.test("controls are safe while the playlist is empty or unloaded", async () => {
  await withController(async (controller, audio) => {
    controller.previousSong()
    controller.nextSong()
    controller.togglePlay()
    audio.emit("ended")
    await flush()
    assertEquals(audio.src, "")
    assertEquals(audio.paused, true)
    assertEquals(controller.currentSongIndex, 0)
    assertEquals(showsPaused(controller), true)
  }, { songs: [] })

  await withController(async (controller, audio) => {
    controller.togglePlay()
    await flush()
    assertEquals(controller.songs, [])
    assertEquals(audio.src, "")
  }, { fetchOk: false })
})

Deno.test("rejected playback leaves the controls showing Play", async () => {
  await withController(async (controller, audio) => {
    audio.playResult = "reject"
    controller.togglePlay()
    await flush()
    assertEquals(audio.paused, true)
    assertEquals(showsPaused(controller), true)

    controller.nextSong()
    await flush()
    assertEquals(showsPaused(controller), true)

    audio.playResult = "resolve"
    controller.togglePlay()
    await flush()
    assertEquals(showsPlaying(controller), true)
    controller.togglePlay()
    assertEquals(showsPaused(controller), true)
  })
})

Deno.test("reconnects keep the playlist position and do not stack audio listeners", async () => {
  await withController(async (controller, audio) => {
    controller.nextSong()
    await flush()
    assertEquals(controller.currentSongIndex, 1)

    // Turbo moves the permanent player on navigation: disconnect + connect.
    controller.disconnect()
    controller.playIconTarget.classList.remove("hidden")
    controller.pauseIconTarget.classList.add("hidden")
    controller.connect()
    await flush()
    assertEquals(controller.currentSongIndex, 1)
    assertEquals(controller.songs.length, 3)
    assertEquals(showsPlaying(controller), true)
    assertEquals(audio.listeners.ended.length, 1)

    audio.emit("ended")
    await flush()
    assertEquals(controller.currentSongIndex, 2)

    // Pausing from outside the controls (e.g. media keys) is reflected too.
    audio.pause()
    assertEquals(showsPaused(controller), true)
  })
})
