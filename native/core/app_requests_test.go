package core

import (
	"context"
	"fmt"
	"testing"
	"time"
)

// 并发读满额排队等空位，不直接报错：16 个占满后第 17 个应等
// 任一完成再进入，而不是回「正在处理的请求较多」整页死。
func TestBeginReadQueuesWhenFull(t *testing.T) {
	engine := &nativeEngine{}
	ctx := context.Background()
	finishes := make([]func(), 0, 16)
	for i := 0; i < 16; i++ {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session: fmt.Sprintf("s%d", i), Sequence: 1,
		})
		if err != nil {
			t.Fatalf("begin %d: %v", i, err)
		}
		finishes = append(finishes, finish)
	}
	done := make(chan error, 1)
	go func() {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session: "queued", Sequence: 1,
		})
		if err == nil {
			finish()
		}
		done <- err
	}()
	select {
	case err := <-done:
		t.Fatalf("queued read returned early: %v", err)
	case <-time.After(150 * time.Millisecond):
	}
	finishes[0]()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("queued read after slot freed: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("queued read never entered")
	}
	for _, finish := range finishes[1:] {
		finish()
	}
}

// 排队期间 ctx 取消应及时退出，不占等。
func TestBeginReadQueueCancel(t *testing.T) {
	engine := &nativeEngine{}
	ctx := context.Background()
	finishes := make([]func(), 0, 16)
	for i := 0; i < 16; i++ {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session: fmt.Sprintf("s%d", i), Sequence: 1,
		})
		if err != nil {
			t.Fatalf("begin %d: %v", i, err)
		}
		finishes = append(finishes, finish)
	}
	defer func() {
		for _, finish := range finishes {
			finish()
		}
	}()
	waitCtx, cancel := context.WithCancel(ctx)
	done := make(chan error, 1)
	go func() {
		_, _, err := engine.beginRead(waitCtx, nativeInput{
			Session: "queued", Sequence: 1,
		})
		done <- err
	}()
	time.Sleep(100 * time.Millisecond)
	cancel()
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("cancelled queued read succeeded")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("cancelled queued read never exited")
	}
}

func TestBeginReadQueueCancelsPreviousSessionWhenFull(t *testing.T) {
	engine := &nativeEngine{}
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	finishes := make([]func(), 0, 16)
	defer func() {
		for _, finish := range finishes {
			if finish != nil {
				finish()
			}
		}
	}()
	var previous context.Context
	for i := 0; i < 16; i++ {
		work, finish, err := engine.beginRead(ctx, nativeInput{
			Session: fmt.Sprintf("s%d", i), Sequence: 1,
		})
		if err != nil {
			t.Fatalf("begin %d: %v", i, err)
		}
		if i == 0 {
			previous = work
		}
		finishes = append(finishes, finish)
	}

	done := make(chan error, 1)
	go func() {
		_, finish, err := engine.beginRead(ctx, nativeInput{
			Session: "s0", Sequence: 2,
		})
		if err == nil {
			finish()
		}
		done <- err
	}()
	select {
	case <-previous.Done():
	case <-time.After(2 * time.Second):
		t.Fatal("queued newer read did not cancel its previous session")
	}
	select {
	case err := <-done:
		t.Fatalf("newer read entered before the previous read finished: %v", err)
	default:
	}
	finishes[0]()
	finishes[0] = nil
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("newer read after previous session finished: %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("newer read never entered after the previous session finished")
	}
}
