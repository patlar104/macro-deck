import Foundation

public enum ChromiumDOMScripts: Sendable {
    /// Installs an idempotent `MutationObserver` on the document root and performs an immediate scan
    /// for ad states, skip buttons, and modal overlays, returning JSON matching `ChromiumDOMScanResult`.
    public static func ensureObserverAndScanScript(config: WatcherConfiguration) -> String {
        let autoSkipAds = config.autoSkipAds ? "true" : "false"
        let autoDismissOverlays = config.autoDismissOverlays ? "true" : "false"
        let autoSkipIntro = config.autoSkipIntro ? "true" : "false"
        let cooldownMs = max(500, Int((config.postClickCooldownSeconds * 1000.0).rounded()))

        return """
        (() => {
          const state = window.__macroDeckWatcher || (window.__macroDeckWatcher = {
            observer: null,
            isScanning: false,
            savedAdState: null,
            config: null,
            pending: {
              clickedSkip: false,
              clickSignature: null,
              clickedLabel: null,
              dismissedOverlayCount: 0
            },
            lastResult: null
          });

          state.config = {
            autoSkipAds: \(autoSkipAds),
            autoDismissOverlays: \(autoDismissOverlays),
            autoSkipIntro: \(autoSkipIntro),
            postClickCooldownMs: \(cooldownMs)
          };

          const findPrimaryVideo = () => {
            const videos = Array.from(document.querySelectorAll('video'));
            if (videos.length === 0) return null;
            for (const v of videos) {
              const r = v.getBoundingClientRect();
              if (r.width > 0 && r.height > 0 && !v.paused) return v;
            }
            for (const v of videos) {
              const r = v.getBoundingClientRect();
              if (r.width > 0 && r.height > 0) return v;
            }
            return videos[0];
          };

          const isElementVisible = (el) => {
            if (!el || el.hidden || el.disabled) return false;
            if (el.getAttribute('aria-hidden') === 'true') return false;
            const st = window.getComputedStyle(el);
            if (!st || st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity || '1') <= 0) {
              return false;
            }
            const viewportWidth = document.documentElement ? document.documentElement.clientWidth : window.innerWidth;
            if (viewportWidth > 0) {
              const rect = el.getBoundingClientRect();
              if (rect.width <= 0 || rect.height <= 0) return false;
            }
            return true;
          };

          const runScan = (isDirectPoll) => {
            if (state.isScanning) {
              return state.lastResult || {
                foundVideo: false,
                adShowing: false,
                adAction: null,
                playbackRateClamped: false,
                playbackRate: null,
                currentTime: null,
                duration: null,
                muted: null,
                fullscreen: false,
                clickedSkip: false,
                clickSignature: null,
                clickedLabel: null,
                clickedNextEpisode: false,
                dismissedOverlayCount: 0,
                observerInstalled: Boolean(state.observer),
                url: window.location ? String(window.location.href || '') : null,
                title: document.title ? String(document.title) : null
              };
            }

            state.isScanning = true;
            try {
              const cfg = state.config;
              const video = findPrimaryVideo();
              const adSelector = '.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]';
              const adShowing = document.querySelector(adSelector) !== null;

              let adAction = null;
              let playbackRateClamped = false;

              if (adShowing && video && cfg.autoSkipAds) {
                if (!state.savedAdState) {
                  const initialRate = Number(video.playbackRate);
                  state.savedAdState = {
                    muted: Boolean(video.muted),
                    playbackRate: (Number.isFinite(initialRate) && initialRate > 0) ? initialRate : 1.0
                  };
                }

                video.muted = true;
                let setterThrew = false;
                try {
                  video.playbackRate = 16;
                } catch (_) {
                  setterThrew = true;
                }

                const actualRate = Number(video.playbackRate);
                if (setterThrew || !Number.isFinite(actualRate) || actualRate < 16) {
                  playbackRateClamped = true;
                  const duration = Number(video.duration);
                  const seekableLength = (video.seekable && typeof video.seekable.length === 'number')
                    ? video.seekable.length
                    : 1;
                  if (Number.isFinite(duration) && duration > 0.5 && seekableLength > 0) {
                    const targetTime = Math.max(0, duration - 0.5);
                    if (!Number.isFinite(video.currentTime) || video.currentTime < targetTime) {
                      try {
                        video.currentTime = targetTime;
                      } catch (_) {}
                    }
                    adAction = 'seek_end_fallback';
                  }
                } else {
                  adAction = 'fast_forward_16x';
                }
              } else if (!adShowing && video && state.savedAdState) {
                video.muted = Boolean(state.savedAdState.muted);
                try {
                  video.playbackRate = state.savedAdState.playbackRate;
                } catch (_) {}
                state.savedAdState = null;
                adAction = 'restored';
              }

              let clickedSkip = false;
              let clickSignature = null;
              let clickedLabel = null;

              const skipCandidates = Array.from(new Set(document.querySelectorAll(
                '.ytp-ad-skip-button, .ytp-skip-ad-button, [data-testid*="skip"], [data-skip-ad], [data-skip-intro], button, [role="button"], a[role="button"]'
              )));

              for (const el of skipCandidates) {
                if (!isElementVisible(el)) continue;

                const explicitAd = el.matches('.ytp-ad-skip-button, .ytp-skip-ad-button, [data-skip-ad]');
                const explicitIntro = el.matches('[data-skip-intro]');
                const testId = (el.getAttribute('data-testid') || '').toLowerCase();
                const ariaLabel = (el.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ');
                const rawText = (el.innerText || el.textContent || '').trim().replace(/\\s+/g, ' ');

                const matchesSkipTestId = testId.includes('skip');
                const skipTextRegex = /^skip(\\s+(ad|ads|intro|recap))?$/i;
                const matchesSkipText = skipTextRegex.test(rawText) || skipTextRegex.test(ariaLabel);

                if (!(explicitAd || explicitIntro || matchesSkipTestId || matchesSkipText)) {
                  continue;
                }

                let sig;
                if (explicitIntro || testId.includes('intro') || testId.includes('recap') || /\\b(intro|recap)\\b/i.test(rawText) || /\\b(intro|recap)\\b/i.test(ariaLabel)) {
                  sig = 'skip_intro';
                } else if (explicitAd || testId.includes('ad') || /\\bad(s)?\\b/i.test(rawText) || /\\bad(s)?\\b/i.test(ariaLabel)) {
                  sig = 'skip_ad';
                } else {
                  sig = adShowing ? 'skip_ad' : 'skip_intro';
                }

                if (sig === 'skip_ad' && !cfg.autoSkipAds) continue;
                if (sig === 'skip_intro' && !cfg.autoSkipIntro) continue;

                const lastClickedTs = Number(el.getAttribute('data-macrodeck-clicked-ts') || '0');
                if (lastClickedTs > 0 && (Date.now() - lastClickedTs) < cfg.postClickCooldownMs) {
                  continue;
                }

                el.setAttribute('data-macrodeck-clicked-ts', String(Date.now()));
                try {
                  el.click();
                } catch (_) {}

                clickedSkip = true;
                clickSignature = sig;
                clickedLabel = rawText || ariaLabel || sig;
                break;
              }

              let dismissedOverlayCount = 0;
              if (cfg.autoDismissOverlays) {
                const allVideos = Array.from(document.querySelectorAll('video'));
                const overlays = document.querySelectorAll('[data-macrodeck-overlay], .ytp-popup, [role="dialog"]');
                for (const overlay of overlays) {
                  if (overlay === document.documentElement || overlay === document.body || overlay.tagName === 'VIDEO') {
                    continue;
                  }
                  if (allVideos.some((v) => overlay === v || overlay.contains(v))) {
                    continue;
                  }
                  if (overlay.getAttribute('data-macrodeck-dismissed') === 'true') {
                    continue;
                  }
                  const st = window.getComputedStyle(overlay);
                  if (st && (st.display === 'none' || st.visibility === 'hidden')) {
                    continue;
                  }

                  overlay.setAttribute('data-macrodeck-dismissed', 'true');
                  overlay.setAttribute('aria-hidden', 'true');
                  overlay.style.setProperty('display', 'none', 'important');
                  overlay.style.setProperty('pointer-events', 'none', 'important');
                  dismissedOverlayCount += 1;
                }

                for (const node of [document.documentElement, document.body]) {
                  if (!node) continue;
                  const st = window.getComputedStyle(node);
                  if (node.style.overflow === 'hidden' || (st && (st.overflow === 'hidden' || st.overflowY === 'hidden'))) {
                    node.style.setProperty('overflow', 'auto', 'important');
                    node.style.setProperty('overflow-y', 'auto', 'important');
                  }
                }
              }

              if (!isDirectPoll) {
                if (clickedSkip) {
                  state.pending.clickedSkip = true;
                  state.pending.clickSignature = clickSignature;
                  state.pending.clickedLabel = clickedLabel;
                }
                if (dismissedOverlayCount > 0) {
                  state.pending.dismissedOverlayCount += dismissedOverlayCount;
                }
              } else {
                if (!clickedSkip && state.pending.clickedSkip) {
                  clickedSkip = true;
                  clickSignature = state.pending.clickSignature;
                  clickedLabel = state.pending.clickedLabel;
                }
                dismissedOverlayCount += state.pending.dismissedOverlayCount;
                state.pending = {
                  clickedSkip: false,
                  clickSignature: null,
                  clickedLabel: null,
                  dismissedOverlayCount: 0
                };
              }

              const result = {
                foundVideo: Boolean(video),
                adShowing,
                adAction,
                playbackRateClamped,
                playbackRate: video && Number.isFinite(Number(video.playbackRate)) ? Number(video.playbackRate) : null,
                currentTime: video && Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
                duration: video && Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
                muted: video ? Boolean(video.muted) : null,
                fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement),
                clickedSkip,
                clickSignature,
                clickedLabel,
                clickedNextEpisode: false,
                dismissedOverlayCount,
                observerInstalled: Boolean(state.observer),
                url: window.location && window.location.href ? String(window.location.href) : null,
                title: document.title ? String(document.title) : null
              };

              state.lastResult = result;
              return result;
            } finally {
              state.isScanning = false;
            }
          };

          if (!state.observer) {
            const root = document.documentElement || document.body;
            if (root && typeof MutationObserver !== 'undefined') {
              state.observer = new MutationObserver((mutations) => {
                const relevant = mutations.some((m) => {
                  if (m.type !== 'attributes') return true;
                  return m.attributeName !== 'data-macrodeck-clicked-ts'
                    && m.attributeName !== 'data-macrodeck-dismissed';
                });
                if (relevant) {
                  runScan(false);
                }
              });
              state.observer.observe(root, {
                childList: true,
                subtree: true,
                attributes: true
              });
            }
          }

          return JSON.stringify(runScan(true));
        })();
        """
    }

    public static func skipIntroScript(seconds: Double) -> String {
        let safeSeconds = max(seconds, 0.0)
        return """
        (() => {
          const videos = Array.from(document.querySelectorAll('video'));
          const video = videos.find((v) => {
            const r = v.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }) || videos[0] || null;

          if (!video) {
            return JSON.stringify({
              foundVideo: false,
              adShowing: false,
              playbackRateClamped: false,
              clickedSkip: false,
              clickedNextEpisode: false,
              dismissedOverlayCount: 0,
              observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
              url: window.location && window.location.href ? String(window.location.href) : null,
              title: document.title ? String(document.title) : null
            });
          }

          const current = Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : 0;
          let target = current + \(safeSeconds);
          const dur = Number(video.duration);
          if (Number.isFinite(dur) && dur > 0) {
            target = Math.min(target, Math.max(0, dur - 0.1));
          }
          try {
            video.currentTime = target;
          } catch (_) {}

          return JSON.stringify({
            foundVideo: true,
            adShowing: document.querySelector('.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]') !== null,
            playbackRateClamped: false,
            playbackRate: Number.isFinite(Number(video.playbackRate)) ? Number(video.playbackRate) : null,
            currentTime: Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
            duration: Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
            muted: Boolean(video.muted),
            fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement),
            clickedSkip: false,
            clickedNextEpisode: false,
            dismissedOverlayCount: 0,
            observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
            url: window.location && window.location.href ? String(window.location.href) : null,
            title: document.title ? String(document.title) : null
          });
        })();
        """
    }

    public static func setPlaybackRateScript(rate: Double) -> String {
        let safeRate = max(0.25, min(rate, 16.0))
        return """
        (() => {
          const videos = Array.from(document.querySelectorAll('video'));
          const video = videos.find((v) => {
            const r = v.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }) || videos[0] || null;

          if (!video) {
            return JSON.stringify({
              foundVideo: false,
              adShowing: false,
              playbackRateClamped: false,
              clickedSkip: false,
              clickedNextEpisode: false,
              dismissedOverlayCount: 0,
              observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
              url: window.location && window.location.href ? String(window.location.href) : null,
              title: document.title ? String(document.title) : null
            });
          }

          let setterThrew = false;
          try {
            video.playbackRate = \(safeRate);
          } catch (_) {
            setterThrew = true;
          }
          const actualRate = Number(video.playbackRate);
          const clamped = setterThrew || !Number.isFinite(actualRate) || Math.abs(actualRate - \(safeRate)) > 0.01;

          return JSON.stringify({
            foundVideo: true,
            adShowing: document.querySelector('.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]') !== null,
            playbackRateClamped: clamped,
            playbackRate: Number.isFinite(actualRate) ? actualRate : null,
            currentTime: Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
            duration: Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
            muted: Boolean(video.muted),
            fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement),
            clickedSkip: false,
            clickedNextEpisode: false,
            dismissedOverlayCount: 0,
            observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
            url: window.location && window.location.href ? String(window.location.href) : null,
            title: document.title ? String(document.title) : null
          });
        })();
        """
    }

    public static func toggleMuteScript() -> String {
        """
        (() => {
          const videos = Array.from(document.querySelectorAll('video'));
          const video = videos.find((v) => {
            const r = v.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }) || videos[0] || null;

          if (!video) {
            return JSON.stringify({
              foundVideo: false,
              adShowing: false,
              playbackRateClamped: false,
              clickedSkip: false,
              clickedNextEpisode: false,
              dismissedOverlayCount: 0,
              observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
              url: window.location && window.location.href ? String(window.location.href) : null,
              title: document.title ? String(document.title) : null
            });
          }

          video.muted = !Boolean(video.muted);

          return JSON.stringify({
            foundVideo: true,
            adShowing: document.querySelector('.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]') !== null,
            playbackRateClamped: false,
            playbackRate: Number.isFinite(Number(video.playbackRate)) ? Number(video.playbackRate) : null,
            currentTime: Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
            duration: Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
            muted: Boolean(video.muted),
            fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement),
            clickedSkip: false,
            clickedNextEpisode: false,
            dismissedOverlayCount: 0,
            observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
            url: window.location && window.location.href ? String(window.location.href) : null,
            title: document.title ? String(document.title) : null
          });
        })();
        """
    }

    public static func toggleFullscreenScript() -> String {
        """
        (() => {
          const videos = Array.from(document.querySelectorAll('video'));
          const video = videos.find((v) => {
            const r = v.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }) || videos[0] || null;

          const activeFS = document.fullscreenElement || document.webkitFullscreenElement;
          let targetFullscreenState = Boolean(activeFS);

          if (activeFS) {
            targetFullscreenState = false;
            try {
              const exitFn = document.exitFullscreen || document.webkitExitFullscreen;
              if (typeof exitFn === 'function') {
                const res = exitFn.call(document);
                if (res && typeof res.catch === 'function') res.catch(() => {});
              }
            } catch (_) {}
          } else {
            const target = (video && (video.closest('.html5-video-player, [data-player-container], .player-container') || video)) || document.documentElement;
            if (target) {
              try {
                const reqFn = target.requestFullscreen || target.webkitRequestFullscreen;
                if (typeof reqFn === 'function') {
                  targetFullscreenState = true;
                  const res = reqFn.call(target);
                  if (res && typeof res.catch === 'function') res.catch(() => {});
                }
              } catch (_) {}
            }
          }

          return JSON.stringify({
            foundVideo: Boolean(video),
            adShowing: document.querySelector('.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]') !== null,
            playbackRateClamped: false,
            playbackRate: video && Number.isFinite(Number(video.playbackRate)) ? Number(video.playbackRate) : null,
            currentTime: video && Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
            duration: video && Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
            muted: video ? Boolean(video.muted) : null,
            fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement || targetFullscreenState),
            clickedSkip: false,
            clickedNextEpisode: false,
            dismissedOverlayCount: 0,
            observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
            url: window.location && window.location.href ? String(window.location.href) : null,
            title: document.title ? String(document.title) : null
          });
        })();
        """
    }

    public static func clickNextEpisodeScript() -> String {
        """
        (() => {
          const videos = Array.from(document.querySelectorAll('video'));
          const video = videos.find((v) => {
            const r = v.getBoundingClientRect();
            return r.width > 0 && r.height > 0;
          }) || videos[0] || null;

          const isVisible = (el) => {
            if (!el || el.hidden || el.disabled) return false;
            if (el.getAttribute('aria-hidden') === 'true') return false;
            const st = window.getComputedStyle(el);
            if (!st || st.display === 'none' || st.visibility === 'hidden' || parseFloat(st.opacity || '1') <= 0) {
              return false;
            }
            const viewportWidth = document.documentElement ? document.documentElement.clientWidth : window.innerWidth;
            if (viewportWidth > 0) {
              const rect = el.getBoundingClientRect();
              if (rect.width <= 0 || rect.height <= 0) return false;
            }
            return true;
          };

          const candidates = Array.from(new Set(document.querySelectorAll(
            '[data-testid*="next-ep"], .ytp-next-button, .button-nfplayer-next-episode, [aria-label*="Next" i], button, [role="button"], a, a[role="button"]'
          )));

          let clickedNextEpisode = false;
          let clickedLabel = null;
          let clickSignature = null;

          for (const el of candidates) {
            if (!isVisible(el)) continue;

            const explicitMatch = el.matches('[data-testid*="next-ep"], .ytp-next-button, .button-nfplayer-next-episode, [aria-label*="Next" i]');
            const ariaLabel = (el.getAttribute('aria-label') || '').trim().replace(/\\s+/g, ' ');
            const rawText = (el.innerText || el.textContent || '').trim().replace(/\\s+/g, ' ');
            const textMatch = /^next(\\s+ep(isode)?)?$/i.test(rawText);

            if (!explicitMatch && !textMatch) continue;

            try {
              el.click();
            } catch (_) {}

            clickedNextEpisode = true;
            clickSignature = 'next_episode';
            clickedLabel = rawText || ariaLabel || 'Next Episode';
            break;
          }

          return JSON.stringify({
            foundVideo: Boolean(video),
            adShowing: document.querySelector('.ad-showing, .ad-interrupting, [data-ad-playing="true"], [data-mock-ad="true"]') !== null,
            playbackRateClamped: false,
            playbackRate: video && Number.isFinite(Number(video.playbackRate)) ? Number(video.playbackRate) : null,
            currentTime: video && Number.isFinite(Number(video.currentTime)) ? Number(video.currentTime) : null,
            duration: video && Number.isFinite(Number(video.duration)) ? Number(video.duration) : null,
            muted: video ? Boolean(video.muted) : null,
            fullscreen: Boolean(document.fullscreenElement || document.webkitFullscreenElement),
            clickedSkip: false,
            clickSignature,
            clickedLabel,
            clickedNextEpisode,
            dismissedOverlayCount: 0,
            observerInstalled: Boolean(window.__macroDeckWatcher && window.__macroDeckWatcher.observer),
            url: window.location && window.location.href ? String(window.location.href) : null,
            title: document.title ? String(document.title) : null
          });
        })();
        """
    }
}
