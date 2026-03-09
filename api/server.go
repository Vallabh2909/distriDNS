package main

import (
	"context"
	"crypto/tls"
	"crypto/x509"
	"encoding/json"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"strconv"
	"strings"
	"time"

	clientv3 "go.etcd.io/etcd/client/v3"
)

// DNSRecord represents a CoreDNS-compatible DNS record
type DNSRecord struct {
	Domain   string `json:"domain"`
	Suffix   string `json:"suffix,omitempty"`
	Host     string `json:"host,omitempty"`
	TTL      int    `json:"ttl"`
	Priority int    `json:"priority,omitempty"`
	Weight   int    `json:"weight,omitempty"`
	Port     int    `json:"port,omitempty"`
	Text     string `json:"text,omitempty"`
	Mail     bool   `json:"mail,omitempty"`
	Target   string `json:"target,omitempty"`
}

// CoreDNSRecord represents the etcd value format for CoreDNS
type CoreDNSRecord struct {
	Host     string `json:"host,omitempty"`
	TTL      int    `json:"ttl"`
	Priority int    `json:"priority,omitempty"`
	Weight   int    `json:"weight,omitempty"`
	Port     int    `json:"port,omitempty"`
	Text     string `json:"text,omitempty"`
	Mail     bool   `json:"mail,omitempty"`
	Target   string `json:"target,omitempty"`
}

type APIResponse struct {
	Success bool        `json:"success"`
	Message string      `json:"message,omitempty"`
	Data    interface{} `json:"data,omitempty"`
}

type Config struct {
	EtcdEndpoint string
	EtcdCA       string
	EtcdCert     string
	EtcdKey      string
	APIPort      string
}

var etcdClient *clientv3.Client

const etcdPrefix = "/skydns/"

func main() {
	config := loadConfig()
	logInfo("Starting vDNS REST API Server")
	logInfo(fmt.Sprintf("Etcd Endpoint: %s", config.EtcdEndpoint))
	logInfo(fmt.Sprintf("API Port: %s", config.APIPort))

	var err error
	etcdClient, err = initEtcdClient(config)
	if err != nil {
		logError(fmt.Sprintf("Failed to initialize etcd client: %v", err))
		os.Exit(1)
	}
	defer etcdClient.Close()
	logInfo("Successfully connected to etcd")

	mux := http.NewServeMux()
	mux.HandleFunc("/records", handleRecords)
	mux.HandleFunc("/records/", handleRecordWithDomain)
	mux.HandleFunc("/health", handleHealth)

	logInfo(fmt.Sprintf("Server listening on port %s", config.APIPort))
	if err := http.ListenAndServe(":"+config.APIPort, loggingMiddleware(mux)); err != nil {
		logError(fmt.Sprintf("Server failed: %v", err))
		os.Exit(1)
	}
}

func loadConfig() Config {
	config := Config{
		EtcdEndpoint: getEnv("ETCD_ENDPOINT", "https://127.0.0.1:2379"),
		EtcdCA:       getEnv("ETCD_CA", "/ca.crt"),
		EtcdCert:     getEnv("ETCD_CERT", "/tls.crt"),
		EtcdKey:      getEnv("ETCD_KEY", "/tls.key"),
		APIPort:      getEnv("API_PORT", "8000"),
	}
	return config
}

func getEnv(key, defaultValue string) string {
	if value := os.Getenv(key); value != "" {
		return value
	}
	return defaultValue
}

func initEtcdClient(config Config) (*clientv3.Client, error) {
	logInfo(fmt.Sprintf("Loading CA cert from: %s", config.EtcdCA))
	caCert, err := os.ReadFile(config.EtcdCA)
	if err != nil {
		return nil, fmt.Errorf("failed to read CA cert: %v", err)
	}

	logInfo(fmt.Sprintf("Loading client cert from: %s", config.EtcdCert))
	logInfo(fmt.Sprintf("Loading client key from: %s", config.EtcdKey))
	clientCert, err := tls.LoadX509KeyPair(config.EtcdCert, config.EtcdKey)
	if err != nil {
		return nil, fmt.Errorf("failed to load client cert/key: %v", err)
	}

	caCertPool := x509.NewCertPool()
	if !caCertPool.AppendCertsFromPEM(caCert) {
		return nil, fmt.Errorf("failed to append CA cert")
	}

	tlsConfig := &tls.Config{
		Certificates: []tls.Certificate{clientCert},
		RootCAs:      caCertPool,
	}

	client, err := clientv3.New(clientv3.Config{
		Endpoints:   []string{config.EtcdEndpoint},
		DialTimeout: 5 * time.Second,
		TLS:         tlsConfig,
	})
	if err != nil {
		return nil, fmt.Errorf("failed to create etcd client: %v", err)
	}

	return client, nil
}

func handleRecords(w http.ResponseWriter, r *http.Request) {
	switch r.Method {
	case http.MethodPost:
		addRecord(w, r)
	case http.MethodGet:
		listRecords(w, r)
	default:
		respondJSON(w, http.StatusMethodNotAllowed, APIResponse{
			Success: false,
			Message: "Method not allowed",
		})
	}
}

func handleRecordWithDomain(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/records/")
	if path == "" {
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Domain is required",
		})
		return
	}

	// Parse domain and suffix from path
	// Format: domain/suffix or just domain
	parts := strings.Split(path, "/")
	domain := parts[0]
	suffix := ""

	if len(parts) > 1 {
		suffix = parts[1]
	}

	switch r.Method {
	case http.MethodPut:
		if suffix == "" {
			respondJSON(w, http.StatusBadRequest, APIResponse{
				Success: false,
				Message: "Suffix is required for update. Use: /records/{domain}/{suffix}",
			})
			return
		}
		updateRecord(w, r, domain, suffix)
	case http.MethodDelete:
		if suffix == "" {
			// Delete all records for domain
			deleteAllRecordsForDomain(w, r, domain)
		} else {
			// Delete specific record
			deleteRecord(w, r, domain, suffix)
		}
	default:
		respondJSON(w, http.StatusMethodNotAllowed, APIResponse{
			Success: false,
			Message: "Method not allowed",
		})
	}
}

func handleHealth(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	_, err := etcdClient.Get(ctx, "/health")
	if err != nil {
		respondJSON(w, http.StatusServiceUnavailable, APIResponse{
			Success: false,
			Message: "Etcd connection failed",
		})
		return
	}

	respondJSON(w, http.StatusOK, APIResponse{
		Success: true,
		Message: "Service is healthy",
	})
}

func addRecord(w http.ResponseWriter, r *http.Request) {
	var record DNSRecord
	body, err := io.ReadAll(r.Body)
	if err != nil {
		logError(fmt.Sprintf("Failed to read request body: %v", err))
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Failed to read request body",
		})
		return
	}
	defer r.Body.Close()

	if err := json.Unmarshal(body, &record); err != nil {
		logError(fmt.Sprintf("Invalid JSON format: %v", err))
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Invalid JSON format",
		})
		return
	}

	if record.Domain == "" || record.TTL == 0 {
		logError("Domain and TTL are required")
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Domain and TTL are required",
		})
		return
	}

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	// Find next available suffix
	baseKey := domainToEtcdKey(record.Domain)
	resp, err := etcdClient.Get(ctx, baseKey+"/", clientv3.WithPrefix())
	if err != nil {
		logError(fmt.Sprintf("Failed to check existing records: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to check existing records: %v", err),
		})
		return
	}

	// Find highest suffix number
	maxSuffix := 0
	for _, kv := range resp.Kvs {
		key := string(kv.Key)
		parts := strings.Split(strings.TrimPrefix(key, baseKey+"/"), "/")
		if len(parts) > 0 {
			if num, err := strconv.Atoi(parts[0]); err == nil && num > maxSuffix {
				maxSuffix = num
			}
		}
	}

	nextSuffix := maxSuffix + 1
	etcdKey := fmt.Sprintf("%s/%d", baseKey, nextSuffix)

	coreDNSRecord := CoreDNSRecord{
		Host:     record.Host,
		TTL:      record.TTL,
		Priority: record.Priority,
		Weight:   record.Weight,
		Port:     record.Port,
		Text:     record.Text,
		Mail:     record.Mail,
		Target:   record.Target,
	}

	recordJSON, err := json.Marshal(coreDNSRecord)
	if err != nil {
		logError(fmt.Sprintf("Failed to marshal record: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: "Failed to marshal record",
		})
		return
	}

	_, err = etcdClient.Put(ctx, etcdKey, string(recordJSON))
	if err != nil {
		logError(fmt.Sprintf("Failed to add record to etcd: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to add record to etcd: %v", err),
		})
		return
	}

	record.Suffix = strconv.Itoa(nextSuffix)
	logInfo(fmt.Sprintf("Added record: %s/%s -> %s (TTL: %d)", record.Domain, record.Suffix, record.Host, record.TTL))
	respondJSON(w, http.StatusCreated, APIResponse{
		Success: true,
		Message: "Record added successfully",
		Data:    record,
	})
}

func updateRecord(w http.ResponseWriter, r *http.Request, domain string, suffix string) {
	var record DNSRecord
	body, err := io.ReadAll(r.Body)
	if err != nil {
		logError(fmt.Sprintf("Failed to read request body: %v", err))
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Failed to read request body",
		})
		return
	}
	defer r.Body.Close()

	if err := json.Unmarshal(body, &record); err != nil {
		logError(fmt.Sprintf("Invalid JSON format: %v", err))
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "Invalid JSON format",
		})
		return
	}

	if record.TTL == 0 {
		logError("TTL is required")
		respondJSON(w, http.StatusBadRequest, APIResponse{
			Success: false,
			Message: "TTL is required",
		})
		return
	}

	record.Domain = domain
	record.Suffix = suffix
	etcdKey := fmt.Sprintf("%s/%s", domainToEtcdKey(domain), suffix)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	resp, err := etcdClient.Get(ctx, etcdKey)
	if err != nil {
		logError(fmt.Sprintf("Failed to check record existence: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to check record existence: %v", err),
		})
		return
	}

	if resp.Count == 0 {
		logError(fmt.Sprintf("Record not found: %s/%s", domain, suffix))
		respondJSON(w, http.StatusNotFound, APIResponse{
			Success: false,
			Message: "Record not found",
		})
		return
	}

	coreDNSRecord := CoreDNSRecord{
		Host:     record.Host,
		TTL:      record.TTL,
		Priority: record.Priority,
		Weight:   record.Weight,
		Port:     record.Port,
		Text:     record.Text,
		Mail:     record.Mail,
		Target:   record.Target,
	}

	recordJSON, err := json.Marshal(coreDNSRecord)
	if err != nil {
		logError(fmt.Sprintf("Failed to marshal record: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: "Failed to marshal record",
		})
		return
	}

	_, err = etcdClient.Put(ctx, etcdKey, string(recordJSON))
	if err != nil {
		logError(fmt.Sprintf("Failed to update record: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to update record: %v", err),
		})
		return
	}

	logInfo(fmt.Sprintf("Updated record: %s/%s -> %s (TTL: %d)", record.Domain, record.Suffix, record.Host, record.TTL))
	respondJSON(w, http.StatusOK, APIResponse{
		Success: true,
		Message: "Record updated successfully",
		Data:    record,
	})
}

func deleteRecord(w http.ResponseWriter, r *http.Request, domain string, suffix string) {
	etcdKey := fmt.Sprintf("%s/%s", domainToEtcdKey(domain), suffix)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	resp, err := etcdClient.Delete(ctx, etcdKey)
	if err != nil {
		logError(fmt.Sprintf("Failed to delete record: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to delete record: %v", err),
		})
		return
	}

	if resp.Deleted == 0 {
		logError(fmt.Sprintf("Record not found: %s/%s", domain, suffix))
		respondJSON(w, http.StatusNotFound, APIResponse{
			Success: false,
			Message: "Record not found",
		})
		return
	}

	logInfo(fmt.Sprintf("Deleted record: %s/%s", domain, suffix))
	respondJSON(w, http.StatusOK, APIResponse{
		Success: true,
		Message: "Record deleted successfully",
	})
}

func deleteAllRecordsForDomain(w http.ResponseWriter, r *http.Request, domain string) {
	baseKey := domainToEtcdKey(domain)

	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	// Delete all keys with this domain prefix
	resp, err := etcdClient.Delete(ctx, baseKey+"/", clientv3.WithPrefix())
	if err != nil {
		logError(fmt.Sprintf("Failed to delete records for domain %s: %v", domain, err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to delete records: %v", err),
		})
		return
	}

	if resp.Deleted == 0 {
		logError(fmt.Sprintf("No records found for domain: %s", domain))
		respondJSON(w, http.StatusNotFound, APIResponse{
			Success: false,
			Message: "No records found for this domain",
		})
		return
	}

	logInfo(fmt.Sprintf("Deleted %d records for domain: %s", resp.Deleted, domain))
	respondJSON(w, http.StatusOK, APIResponse{
		Success: true,
		Message: fmt.Sprintf("Successfully deleted %d records", resp.Deleted),
		Data: map[string]interface{}{
			"domain":  domain,
			"deleted": resp.Deleted,
		},
	})
}

func listRecords(w http.ResponseWriter, r *http.Request) {
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()

	resp, err := etcdClient.Get(ctx, etcdPrefix, clientv3.WithPrefix())
	if err != nil {
		logError(fmt.Sprintf("Failed to list records: %v", err))
		respondJSON(w, http.StatusInternalServerError, APIResponse{
			Success: false,
			Message: fmt.Sprintf("Failed to list records: %v", err),
		})
		return
	}

	records := make([]map[string]interface{}, 0)
	for _, kv := range resp.Kvs {
		var coreDNSRecord CoreDNSRecord
		if err := json.Unmarshal(kv.Value, &coreDNSRecord); err != nil {
			logError(fmt.Sprintf("Failed to unmarshal record: %v", err))
			continue
		}

		domain, suffix := etcdKeyToDomainAndSuffix(string(kv.Key))
		record := map[string]interface{}{
			"domain": domain,
			"suffix": suffix,
			"host":   coreDNSRecord.Host,
			"ttl":    coreDNSRecord.TTL,
		}

		if coreDNSRecord.Priority > 0 {
			record["priority"] = coreDNSRecord.Priority
		}
		if coreDNSRecord.Weight > 0 {
			record["weight"] = coreDNSRecord.Weight
		}
		if coreDNSRecord.Port > 0 {
			record["port"] = coreDNSRecord.Port
		}
		if coreDNSRecord.Text != "" {
			record["text"] = coreDNSRecord.Text
		}
		if coreDNSRecord.Mail {
			record["mail"] = coreDNSRecord.Mail
		}
		if coreDNSRecord.Target != "" {
			record["target"] = coreDNSRecord.Target
		}

		records = append(records, record)
	}

	logInfo(fmt.Sprintf("Listed %d records", len(records)))
	respondJSON(w, http.StatusOK, APIResponse{
		Success: true,
		Message: fmt.Sprintf("Found %d records", len(records)),
		Data:    records,
	})
}

func domainToEtcdKey(domain string) string {
	parts := strings.Split(strings.TrimSuffix(domain, "."), ".")
	reversed := make([]string, len(parts))
	for i, part := range parts {
		reversed[len(parts)-1-i] = part
	}
	return etcdPrefix + strings.Join(reversed, "/")
}

func etcdKeyToDomainAndSuffix(key string) (string, string) {
	key = strings.TrimPrefix(key, etcdPrefix)
	parts := strings.Split(key, "/")

	// Last part is the suffix
	suffix := ""
	domainParts := parts
	if len(parts) > 0 {
		suffix = parts[len(parts)-1]
		domainParts = parts[:len(parts)-1]
	}

	// Reverse domain parts
	reversed := make([]string, len(domainParts))
	for i, part := range domainParts {
		reversed[len(domainParts)-1-i] = part
	}

	domain := strings.Join(reversed, ".")
	return domain, suffix
}

func respondJSON(w http.ResponseWriter, status int, response APIResponse) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	json.NewEncoder(w).Encode(response)
}

func loggingMiddleware(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		logInfo(fmt.Sprintf("Request: %s %s from %s", r.Method, r.URL.Path, r.RemoteAddr))
		next.ServeHTTP(w, r)
		logInfo(fmt.Sprintf("Completed: %s %s in %v", r.Method, r.URL.Path, time.Since(start)))
	})
}

func logInfo(message string) {
	log.Printf("[INFO] %s %s\n", time.Now().Format("2006-01-02 15:04:05"), message)
}

func logError(message string) {
	log.Printf("[ERROR] %s %s\n", time.Now().Format("2006-01-02 15:04:05"), message)
}
