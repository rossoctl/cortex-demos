// creds/main.go -- the credential-injection fixtures, live: a fake control plane
// that speaks moca's lookup wire, and a TLS upstream that echoes what it received.
//
// This is the conformance suite's icWorld (remote-worker/egress/conformance/creds.go)
// as a long-running program, so the injection can be shown under the real systemd
// unit instead of only in the suite: POST /v1/egress/credential with a bearer, body
// {"sandbox","host"}, answered with moca's JSON shape for the demo sandbox.
//
// Build it inside moca's remote-worker module (checks-egress.sh does), then:
//
//	creds /run/demo-creds
//
// It generates the interception CA and the upstream CA, writes token, cp-ca.pem,
// ica.crt, ica.key and upstream.pem into the directory, serves the control plane on
// 127.0.0.1:18444 and the echo upstream (up.test, signed by the upstream CA) on
// 127.0.0.1:18443, and idles.
package main

import (
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/tls"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"math/big"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"
)

type ca struct {
	cert *x509.Certificate
	key  *ecdsa.PrivateKey
}

func newCA(name string) (*ca, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return nil, err
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: name},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(24 * time.Hour),
		IsCA: true, BasicConstraintsValid: true, KeyUsage: x509.KeyUsageCertSign | x509.KeyUsageCRLSign,
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, tmpl, &key.PublicKey, key)
	if err != nil {
		return nil, err
	}
	cert, err := x509.ParseCertificate(der)
	if err != nil {
		return nil, err
	}
	return &ca{cert: cert, key: key}, nil
}

// leaf signs a server certificate for name and 127.0.0.1.
func (c *ca) leaf(name string) (tls.Certificate, error) {
	key, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return tls.Certificate{}, err
	}
	tmpl := &x509.Certificate{
		SerialNumber: big.NewInt(time.Now().UnixNano()), Subject: pkix.Name{CommonName: name},
		DNSNames: []string{name}, IPAddresses: []net.IP{net.ParseIP("127.0.0.1")},
		NotBefore: time.Now().Add(-time.Hour), NotAfter: time.Now().Add(24 * time.Hour),
		KeyUsage: x509.KeyUsageDigitalSignature, ExtKeyUsage: []x509.ExtKeyUsage{x509.ExtKeyUsageServerAuth},
	}
	der, err := x509.CreateCertificate(rand.Reader, tmpl, c.cert, &key.PublicKey, c.key)
	if err != nil {
		return tls.Certificate{}, err
	}
	return tls.Certificate{Certificate: [][]byte{der}, PrivateKey: key}, nil
}

func (c *ca) certPEM() []byte {
	return pem.EncodeToMemory(&pem.Block{Type: "CERTIFICATE", Bytes: c.cert.Raw})
}

func write(path string, b []byte, mode os.FileMode) error {
	return os.WriteFile(path, b, mode)
}

func main() {
	dir := os.Args[1]
	icCA, err := newCA("demo interception CA")
	if err != nil {
		die(err)
	}
	upCA, err := newCA("demo upstream CA")
	if err != nil {
		die(err)
	}
	cpCA, err := newCA("demo control-plane CA")
	if err != nil {
		die(err)
	}
	token := fmt.Sprintf("egress-token-%d", time.Now().UnixNano())

	// The echo upstream: reports the Authorization header it received, so the
	// check can prove the proxy replaced the guest's placeholder.
	upCert, err := upCA.leaf("up.test")
	if err != nil {
		die(err)
	}
	upSrv := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			w.Header().Set("Content-Type", "text/plain")
			fmt.Fprintf(w, "upstream saw Authorization: %q X-Injected: %q\n", r.Header.Get("Authorization"), r.Header.Get("X-Injected"))
		}),
	}
	upLn, err := tls.Listen("tcp", "127.0.0.1:18443", &tls.Config{Certificates: []tls.Certificate{upCert}})
	if err != nil {
		die(err)
	}
	go func() { _ = upSrv.Serve(upLn) }()

	// The fake control plane, on moca's lookup wire (creds.go's fakeCP).
	cpCert, err := cpCA.leaf("control-plane")
	if err != nil {
		die(err)
	}
	cpSrv := &http.Server{
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodPost || r.URL.Path != "/v1/egress/credential" {
				http.NotFound(w, r)
				return
			}
			if r.Header.Get("Authorization") != "Bearer "+token {
				w.WriteHeader(http.StatusUnauthorized)
				return
			}
			var req struct{ Sandbox, Host string }
			if json.NewDecoder(r.Body).Decode(&req) != nil {
				w.WriteHeader(http.StatusBadRequest)
				return
			}
			if req.Sandbox != "sid-demo" || req.Host != "up.test" {
				w.WriteHeader(http.StatusNotFound)
				_, _ = io.WriteString(w, `{"error":"no_credential"}`)
				return
			}
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"subject": "demo-owner", "ttlSeconds": 60,
				"credentials": []map[string]any{{
					"name": "demo", "port": 18443, "pathPrefix": "/",
					"headers": []map[string]string{
						{"name": "Authorization", "value": "Bearer demo-secret-token"},
						{"name": "X-Injected", "value": "yes"},
					},
				}}})
		}),
	}
	cpLn, err := tls.Listen("tcp", "127.0.0.1:18444", &tls.Config{Certificates: []tls.Certificate{cpCert}})
	if err != nil {
		die(err)
	}
	go func() { _ = cpSrv.Serve(cpLn) }()

	files := map[string][]byte{
		"token":        []byte(token + "\n"),
		"cp-ca.pem":    cpCA.certPEM(),
		"ica.crt":      icCA.certPEM(),
		"ica.key":      nil, // filled below
		"upstream.pem": upCA.certPEM(),
	}
	kd, err := x509.MarshalPKCS8PrivateKey(icCA.key)
	if err != nil {
		die(err)
	}
	files["ica.key"] = pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: kd})
	for name, b := range files {
		if err := write(filepath.Join(dir, name), b, 0644); err != nil {
			die(err)
		}
	}
	fmt.Println("creds: control plane https://127.0.0.1:18444, upstream https://up.test:18443, files in " + dir)
	select {}
}

func die(err error) {
	fmt.Fprintf(os.Stderr, "creds: %v\n", err)
	os.Exit(1)
}
