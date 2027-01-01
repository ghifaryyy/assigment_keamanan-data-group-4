package handler

import (
	"errors"
	"io"
	"net/http"
	"sync"
	"time"

	"onprem_release/internal/auth"
	"onprem_release/internal/httpx"
	"onprem_release/internal/model"
	"onprem_release/internal/store"
)

var (
	loginMu       sync.Mutex
	loginFails    = map[string]int{}
	loginLockedAt = map[string]time.Time{}
)

const dummyPasswordHash = "$2a$10$N9qo8uLOickgx2ZMRZoMyeIjZAgcfl7p92ldGxad68LJZdL17lhWy"

// TASK A1 — login.
//
// POST /api/v1/login   {"username": "...", "password": "..."}
//
//  1. Read the body (httpx.DecodeJSON); a missing field -> 400.
//  2. Tell the audit middleware which username was attempted:
//     if info := model.AuditInfoFromContext(r.Context()); info != nil { info.Username = ... }
//  3. LOCKOUT: after 5 failed attempts in a row for a username, answer 429 for the next
//     15 minutes for that username, even with the correct password. A successful
//     login resets the counter. Check the lockout BEFORE checking the password.
//     A package-level variable is enough, for example:
//     var (mu sync.Mutex; fails = map[string]int{}; lockedUntil = map[string]time.Time{})
//     (the mutex is needed because every request runs in its own goroutine).
//     Count failures for unknown usernames too, otherwise 429 tells which names exist.
//  4. Find the user (h.Store.GetUserByUsername; store.ErrNotFound means unknown user).
//     An unknown user and a wrong password must give the SAME answer: 401
//     {"error": "invalid credentials"}, and should take about the same time
//     (hint: still run auth.CheckPassword against a dummy hash when the user does not exist).
//  5. On success: auth.GenerateToken(user, h.Cfg.JWTTTL), set info.UserID, answer 200 {"token": "..."}.
//
// Server errors: httpx.ServerError. Never put a password or a token in a log.
// Check: make run, then make check-api (the login, lockout and audit lines).
func (h *Handler) Login(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := httpx.DecodeJSON(w, r, &body); err != nil {
		if errors.Is(err, io.EOF) {
			httpx.Error(w, http.StatusBadRequest, "missing username or password")
		} else {
			httpx.Error(w, http.StatusBadRequest, "invalid request")
		}
		return
	}
	if body.Username == "" || body.Password == "" {
		httpx.Error(w, http.StatusBadRequest, "missing username or password")
		return
	}

	if info := model.AuditInfoFromContext(r.Context()); info != nil {
		info.Username = body.Username
	}

	loginMu.Lock()
	now := time.Now()
	if until, ok := loginLockedAt[body.Username]; ok {
		if now.Before(until) {
			loginMu.Unlock()
			httpx.Error(w, http.StatusTooManyRequests, "locked")
			return
		}
		delete(loginLockedAt, body.Username)
		delete(loginFails, body.Username)
	}
	loginMu.Unlock()

	user, err := h.Store.GetUserByUsername(r.Context(), body.Username)
	passwordHash := dummyPasswordHash
	if err == nil {
		passwordHash = user.PasswordHash
	} else if !errors.Is(err, store.ErrNotFound) {
		httpx.ServerError(w, err)
		return
	}

	valid := auth.CheckPassword(body.Password, passwordHash)
	if err != nil || user == nil || !valid {
		loginMu.Lock()
		loginFails[body.Username]++
		if loginFails[body.Username] >= 5 {
			loginLockedAt[body.Username] = time.Now().Add(15 * time.Minute)
		}
		loginMu.Unlock()
		httpx.Error(w, http.StatusUnauthorized, "invalid credentials")
		return
	}

	token, err := auth.GenerateToken(user, h.Cfg.JWTTTL)
	if err != nil {
		httpx.ServerError(w, err)
		return
	}
	loginMu.Lock()
	delete(loginFails, body.Username)
	delete(loginLockedAt, body.Username)
	loginMu.Unlock()
	if info := model.AuditInfoFromContext(r.Context()); info != nil {
		info.UserID = &user.ID
		info.Username = user.Username
	}
	httpx.JSON(w, http.StatusOK, map[string]string{"token": token})
}
