import { Controller } from "@hotwired/stimulus"
import { FocusTrap } from "concerns/focus_trap"
import { wrapIndex } from "lib/playlist"

export default class extends Controller {
  static targets = [
    "modal",
    "audio",
    "playIcon",
    "pauseIcon",
    "playPauseButton",
    "currentTime",
    "totalTime",
    "progress",
    "progressBar",
    "songTitle",
    "artistName",
    "artistLink",
    "searchInput",
    "songList",
  ]

  connect() {
    // The player element is turbo-permanent, so Stimulus disconnects and
    // reconnects it on navigation while the audio keeps playing. Keep the
    // playlist state across reconnects instead of resetting it.
    if (!Array.isArray(this.songs)) this.songs = []
    if (!Number.isInteger(this.currentSongIndex)) this.currentSongIndex = 0
    if (!this.volumeInitialized) {
      this.audioTarget.volume = 0.25
      this.volumeInitialized = true
    }
    this.boundHandleEscape = this.handleEscape.bind(this)

    // Set up focus trap
    Object.assign(this, FocusTrap)
    this.setupFocusTrap(this.modalTarget)

    // Load songs (once; a reconnect reuses the loaded playlist)
    if (this.songs.length === 0) {
      this.loadSongs()
    } else {
      this.renderSongList()
    }

    // Set up audio event listeners, removed again on disconnect so reconnects
    // never stack duplicate handlers (which would skip songs on "ended").
    this.audioListeners = {
      timeupdate: () => this.updateProgress(),
      ended: () => this.handleSongEnd(),
      loadedmetadata: () => this.updateDuration(),
      play: () => this.syncControls(),
      playing: () => this.syncControls(),
      pause: () => this.syncControls(),
      error: () => this.syncControls(),
    }
    for (const [name, handler] of Object.entries(this.audioListeners)) {
      this.audioTarget.addEventListener(name, handler)
    }

    this.syncControls()
  }

  disconnect() {
    if (this.audioListeners) {
      for (const [name, handler] of Object.entries(this.audioListeners)) {
        this.audioTarget.removeEventListener(name, handler)
      }
      this.audioListeners = null
    }
    document.removeEventListener("keydown", this.boundHandleEscape)
    this.deactivateFocusTrap()
  }

  handleEscape(event) {
    if (event.key === "Escape") {
      this.closeModal()
    }
  }

  async loadSongs() {
    try {
      const response = await fetch('/music_player.json')
      if (!response.ok) throw new Error(`HTTP ${response.status}`)
      const songs = await response.json()
      this.songs = Array.isArray(songs) ? songs : []
      this.renderSongList()
    } catch (error) {
      console.error('Failed to load songs:', error)
    }
  }

  openModal() {
    this.modalTarget.classList.remove('hidden')
    this.modalTarget.setAttribute("aria-hidden", "false")
    document.body.style.overflow = 'hidden'
    document.addEventListener("keydown", this.boundHandleEscape)
    this.activateFocusTrap()
  }

  closeModal() {
    this.modalTarget.classList.add('hidden')
    this.modalTarget.setAttribute("aria-hidden", "true")
    document.body.style.overflow = ''
    document.removeEventListener("keydown", this.boundHandleEscape)
    this.deactivateFocusTrap()
  }

  togglePlay() {
    if (!this.audioTarget.src) {
      const index = wrapIndex(this.currentSongIndex, this.songs.length)
      if (index === null) return
      this.loadSong(this.songs[index])
    }

    if (this.audioTarget.paused) {
      this.play()
    } else {
      this.audioTarget.pause()
      this.syncControls()
    }
  }

  playNow(event) {
    const songId = parseInt(event.currentTarget.dataset.songId)
    const song = this.songs.find(s => s.id === songId)
    if (song) {
      this.loadAndPlaySong(song)
    }
  }

  nextSong() {
    this.stepSong(1)
  }

  previousSong() {
    this.stepSong(-1)
  }

  stepSong(offset) {
    const index = wrapIndex(this.currentSongIndex + offset, this.songs.length)
    if (index === null) return
    this.loadAndPlaySong(this.songs[index])
  }

  seek(event) {
    const rect = this.progressBarTarget.getBoundingClientRect()
    const percent = (event.clientX - rect.left) / rect.width
    this.audioTarget.currentTime = percent * this.audioTarget.duration
  }

  seekKeyboard(event) {
    if (!this.audioTarget.duration) return

    const step = this.audioTarget.duration * 0.05 // 5% jumps

    switch (event.key) {
      case "ArrowRight":
        event.preventDefault()
        this.audioTarget.currentTime = Math.min(
          this.audioTarget.currentTime + step,
          this.audioTarget.duration
        )
        break
      case "ArrowLeft":
        event.preventDefault()
        this.audioTarget.currentTime = Math.max(
          this.audioTarget.currentTime - step,
          0
        )
        break
    }
  }

  search() {
    this.renderSongList()
  }

  loadSong(song) {
    this.audioTarget.src = song.file

    this.songTitleTarget.textContent = song.title
    this.artistNameTarget.textContent = song.artist
    this.artistLinkTarget.href = song.credit_url

    const index = this.songs.findIndex(s => s.id === song.id)
    if (index !== -1) this.currentSongIndex = index
  }

  loadAndPlaySong(song) {
    this.loadSong(song)
    this.play()
  }

  // Starts playback and keeps the controls in step with the real audio state:
  // a rejected play() (autoplay policy, missing file) leaves them showing Play.
  play() {
    let result
    try {
      result = this.audioTarget.play()
    } catch (error) {
      console.error('Playback failed:', error)
      this.syncControls()
      return Promise.resolve()
    }
    this.syncControls()
    return Promise.resolve(result)
      .catch(error => console.error('Playback failed:', error))
      .finally(() => this.syncControls())
  }

  syncControls() {
    const playing = !this.audioTarget.paused
    this.playIconTarget.classList.toggle('hidden', playing)
    this.pauseIconTarget.classList.toggle('hidden', !playing)
    if (this.hasPlayPauseButtonTarget) {
      this.playPauseButtonTarget.setAttribute("aria-label", playing ? "Pause" : "Play")
    }
  }

  handleSongEnd() {
    if (!this.isLooping) {
      this.nextSong()
    }
  }

  updateProgress() {
    const current = this.audioTarget.currentTime
    const duration = this.audioTarget.duration

    if (!isNaN(duration)) {
      this.currentTimeTarget.textContent = this.formatTime(current)
      const percent = (current / duration) * 100
      this.progressTarget.style.width = `${percent}%`

      // Update ARIA attributes for accessibility
      this.progressBarTarget.setAttribute("aria-valuenow", Math.round(percent))
      this.progressBarTarget.setAttribute("aria-valuetext",
        `${this.formatTime(current)} of ${this.formatTime(duration)}`)
    }
  }

  updateDuration() {
    if (!isNaN(this.audioTarget.duration)) {
      this.totalTimeTarget.textContent = this.formatTime(this.audioTarget.duration)
    }
  }

  formatTime(seconds) {
    const mins = Math.floor(seconds / 60)
    const secs = Math.floor(seconds % 60)
    return `${mins}:${secs.toString().padStart(2, '0')}`
  }

  renderSongList() {
    const searchTerm = this.searchInputTarget.value.toLowerCase()
    const filteredSongs = this.songs.filter(song =>
      song.title.toLowerCase().includes(searchTerm) ||
      song.artist.toLowerCase().includes(searchTerm)
    )

    this.songListTarget.innerHTML = filteredSongs.map(song => `
      <div class="song-item"
            data-song-id="${song.id}"
            data-action="click->music-player#playNow">
        <div class="song-info">
          <div class="song-title">${song.title}</div>
          <div class="song-artist">${song.artist}</div>
        </div>
        <div class="song-duration">${this.formatTime(song.duration)}</div>
      </div>
    `).join('')
  }
}